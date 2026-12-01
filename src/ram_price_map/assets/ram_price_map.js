/* Offline, lossless RAM/price viewer. No requests or external resources. */
(() => {
  'use strict';
  const $=id=>document.getElementById(id),D=JSON.parse($('map-data').textContent),NS='http://www.w3.org/2000/svg',svg=$('figure');
  // The catalog's year selector owns navigation for single-scenario frames.
  if(D.scenarios.length===1&&window.self!==window.top)$('scenario').closest('label').hidden=true;
  const fontData=JSON.parse($('map-fonts').textContent);
  const fontsReady=Promise.all([['regular','normal'],['bold','bold']].map(async([key,weight])=>{
    const f=new FontFace('NetworkMapFont',`url(data:font/ttf;base64,${fontData[key]})`,{weight});document.fonts.add(await f.load());
  }));
  const E=(tag,attrs={},parent=svg,text=null)=>{const el=document.createElementNS(NS,tag);for(const [k,v] of Object.entries(attrs))el.setAttribute(k,v);if(text!==null)el.textContent=text;if(parent)parent.appendChild(el);return el;};
  const T=(x,y,text,size=13,attrs={},parent=svg)=>E('text',{x,y,'font-family':'NetworkMapFont','font-size':size,fill:'#27374b',...attrs},parent,text);
  const fmt=(v,d=2)=>Number(v).toLocaleString('en-GB',{minimumFractionDigits:d,maximumFractionDigits:d});
  const P={x:48,y:105,w:1024,h:664};
  const merc=(lon,lat)=>[6378137*lon*Math.PI/180,6378137*Math.log(Math.tan(Math.PI/4+lat*Math.PI/360))];
  const inv=(x,y)=>[x/6378137*180/Math.PI,(2*Math.atan(Math.exp(y/6378137))-Math.PI/2)*180/Math.PI];
  const positions=D.nodes.map(n=>merc(n.lon,n.lat)),xs=positions.map(p=>p[0]),ys=positions.map(p=>p[1]);
  let iw=Math.max(10000,(Math.max(...xs)-Math.min(...xs))*1.2),ih=Math.max(10000,(Math.max(...ys)-Math.min(...ys))*1.22);
  if(iw/ih<P.w/P.h)iw=ih*P.w/P.h;else ih=iw*P.h/P.w;
  const initial={cx:(Math.max(...xs)+Math.min(...xs))/2,cy:(Math.max(...ys)+Math.min(...ys))/2,w:iw,h:ih},view={...initial};
  // Dense meshes: line strokes, arrowheads and node symbols shrink with the median on-screen line
  // length (proportional below 60 px, never below 30 %); zooming in restores the full size.
  const medianLineLength=(()=>{const L=D.lines.map(l=>Math.hypot(positions[l.to][0]-positions[l.from][0],positions[l.to][1]-positions[l.from][1])/initial.w*P.w).filter(x=>x>0).sort((a,b)=>a-b);return L.length?L[L.length>>1]:Infinity;})();
  const densityScale=()=>Math.max(.3,Math.min(1,medianLineLength*initial.w/view.w/60));
  let nodeScale=1,strokeScale=1;
  const state={scenario:D.initialScenario,mode:'single',time:D.initialTime,start:D.times[0],end:D.times.at(-1),metric:'ram',unit:'mw',focus:null,scope:'all',reference:-1,diffScale:'fit',priceLabels:true,lineLabels:false,nodeLabels:false,lineWidth:D.lineWidth??1};
  const point=([x,y])=>[P.x+(x-view.cx+view.w/2)/view.w*P.w,P.y+(view.cy+view.h/2-y)/view.h*P.h];
  const pathRing=ring=>ring.map((p,i)=>`${i?'L':'M'}${point(merc(p[0],Math.max(-85,Math.min(85,p[1])))).map(v=>v.toFixed(2)).join(',')}`).join('')+'Z';
  const cache=new Map();let packet=null,refPacket=null,values=null,loading=true,version=0,drag=null,dragged=false,renderPending=false;
  const lineById=new Map(D.lines.map(l=>[l.id,l])),zoneIndex=new Map(D.zones.map((z,i)=>[z.id,i]));
  // A bidding zone can cover several countries (merged zone sets, e.g. LU inside DE), so
  // every country of a zone points at that zone and the label carries all of them.
  const countryZone=new Map();D.zones.forEach((z,i)=>(z.countries||[z.id]).forEach(c=>countryZone.set(c,i)));
  const zoneName=z=>z.label||z.id;
  const mergedNote=(D.mergedZones||[]).length?` (merged: ${(D.mergedZones||[]).map(m=>m.countries.join('+')).join(', ')})`:'';
  const mix=(a,b,t)=>`rgb(${a.map((v,i)=>Math.round(v+(b[i]-v)*Math.max(0,Math.min(1,t)))).join(',')})`;
  // Viridis (truncated before its pale yellow end): perceptually uniform, distinct from the price colours.
  const VIRIDIS=[[68,1,84],[72,40,120],[62,73,137],[49,104,142],[38,130,142],[31,158,137],[53,183,121],[110,206,88],[181,222,43]];
  const ramShare=v=>Math.max(0,Math.min(1,v/(ramLimit()||1)));
  const ramColor=v=>{const x=ramShare(v)*(VIRIDIS.length-1),i=Math.min(VIRIDIS.length-2,Math.floor(x));return mix(VIRIDIS[i],VIRIDIS[i+1],x-i);};
  const priceColor=v=>{const t=(v-D.scales.priceMin)/(D.scales.priceMax-D.scales.priceMin||1);return t<.5?mix([68,131,172],[249,235,166],t*2):mix([249,235,166],[197,70,61],t*2-1);};
  // Arrow metric: RAM (MW or % of capacity) or the number of timesteps the FB constraint binds
  // (count, or % of the selected timesteps). Both directions are kept separate.
  const bindMetric=()=>state.metric==='binding';
  const metricKey=positive=>(bindMetric()?(positive?'bindPositive':'bindNegative'):(positive?'positive':'negative'))+(state.unit==='mw'?'':'Pct');
  // Colour and width saturate at a high quantile of all hourly RAM values so outliers do not flatten the scale;
  // binding counts span the selected timesteps.
  const ramLimit=()=>bindMetric()?(state.unit==='mw'?values.count:100):state.unit==='mw'?(D.scales.ramMWCap??D.scales.ramMW):(D.scales.ramPctCap??D.scales.ramPct);
  const ramCapped=()=>!bindMetric()&&(D.scales.ramQuantile??1)<1;
  // Difference mode: RAM(scenario) − RAM(reference) on a diverging purple–green scale (ColorBrewer PRGn).
  const PRGN=[[118,42,131],[153,112,171],[194,165,207],[231,212,232],[247,247,247],[217,240,211],[166,219,160],[90,174,97],[27,120,55]];
  const diffMode=()=>state.reference>=0;
  const refMeta=()=>D.scenarios[state.reference];
  const diffShare=v=>Math.max(-1,Math.min(1,v/(values.diffLimit||1)));
  const diffColor=v=>{const x=(diffShare(v)+1)/2*(PRGN.length-1),i=Math.min(PRGN.length-2,Math.floor(x));return mix(PRGN[i],PRGN[i+1],x-i);};
  const signed=(v,d=2)=>Number.isFinite(v)?(v>0?'+':v<0?'−':'')+fmt(Math.abs(v),d):'not in reference';
  const quantileText=()=>(D.scales.ramQuantile??1)<1?`${fmt(100*D.scales.ramQuantile,0)}th percentile`:'maximum';
  const bindUnit=()=>state.unit==='mw'?' [timesteps]':' [% of timesteps]';
  const ramName=()=>{const mean=state.mode==='single'?'':'Mean ';
    if(bindMetric())return (diffMode()?`Binding difference to ${refMeta().label}`:'FB constraint binding')+(state.unit==='mw'?' [timesteps]':diffMode()?' [percentage points of timesteps]':' [% of timesteps]');
    if(diffMode())return `${mean}RAM difference to ${refMeta().label}`+(state.unit==='mw'?' [MW]':' relative to line capacity [percentage points]');
    return (mean?'Mean RAM':'RAM')+(state.unit==='mw'?' [MW]':' relative to line capacity [%]');};
  const unit=()=>bindMetric()?(state.unit==='mw'?'timesteps':'% of timesteps'):state.unit==='mw'?'MW':'%';
  const meta=()=>D.scenarios[state.scenario];
  function option(sel,value,label){const o=document.createElement('option');o.value=value;o.textContent=label;sel.appendChild(o);}
  D.scenarios.forEach((s,i)=>option($('scenario'),i,s.label));$('scenario').value=state.scenario;
  D.scenarios.forEach((s,i)=>option($('reference'),i,s.label));$('reference').value=state.reference;
  $('diff-scale').querySelector('option[value="fixed"]').textContent=`Fixed across timesteps (${quantileText()} of hourly differences)`;
  for(const id of ['timestep','range-start','range-end']){$(id).min=D.times[0];$(id).max=D.times.at(-1);}
  $('timestep').value=state.time;$('range-start').value=state.start;$('range-end').value=state.end;
  $('time-slider').max=D.times.length-1;$('time-slider').value=D.times.indexOf(state.time);
  async function readScenario(index){
    if(cache.has(index))return cache.get(index);
    const m=D.scenarios[index],raw=atob($(m.block).textContent.trim()),bytes=Uint8Array.from(raw,c=>c.charCodeAt(0));
    const buffer=await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
    const count=m.times.length*m.cnes.length,priceCount=m.times.length*D.zones.length;
    if(buffer.byteLength!==(3*count+priceCount+(m.binding?count:0))*8)throw new Error('Embedded data size mismatch');
    const nums=new Float64Array(buffer),p={positive:nums.subarray(0,count),negative:nums.subarray(count,2*count),capacity:nums.subarray(2*count,3*count),price:nums.subarray(3*count,3*count+priceCount),binding:m.binding?nums.subarray(3*count+priceCount):null};
    cache.set(index,p);while(cache.size>3)cache.delete(cache.keys().next().value);return p;
  }
  function selection(){
    const times=meta().times,start=state.mode==='single'?Number($('timestep').value):Number($('range-start').value),end=state.mode==='single'?start:Number($('range-end').value);
    if(!Number.isSafeInteger(start)||!Number.isSafeInteger(end)||!String(state.mode==='single'?$('timestep').value:$('range-start').value).trim()||!String(state.mode==='single'?$('timestep').value:$('range-end').value).trim())throw new Error('Enter integer model timesteps.');
    if(start>end)throw new Error('The first timestep must be at or before the last.');
    if(start<D.times[0]||end>D.times.at(-1))throw new Error(`Choose timesteps within ${D.times[0]}–${D.times.at(-1)}.`);
    const indices=indicesFor(meta(),start,end);
    if(!indices.length)throw new Error('No saved RAM and price data for this selection in this scenario.');
    return {indices,start,end,count:indices.length,missing:end-start+1-indices.length};
  }
  function indicesFor(m,start,end){const indices=[];m.times.forEach((t,i)=>{if(t>=start&&t<=end)indices.push(i);});return indices;}
  function aggregate(p,sel,m=meta()){
    const n=m.cnes.length,z=D.zones.length,r={positive:new Float64Array(n),negative:new Float64Array(n),capacity:new Float64Array(n),positivePct:new Float64Array(n),negativePct:new Float64Array(n),price:new Float64Array(z),hasBinding:!!p.binding,bindPositive:new Int32Array(n),bindNegative:new Int32Array(n),...sel};
    for(const t of sel.indices){for(let i=0;i<n;i++){const k=t*n+i;r.positive[i]+=p.positive[k];r.negative[i]+=p.negative[k];r.capacity[i]+=p.capacity[k];r.positivePct[i]+=100*p.positive[k]/p.capacity[k];r.negativePct[i]+=100*p.negative[k]/p.capacity[k];if(p.binding){const f=p.binding[k];if(f&1)r.bindPositive[i]++;if(f&2)r.bindNegative[i]++;}}for(let i=0;i<z;i++)r.price[i]+=p.price[t*z+i];}
    for(const key of ['positive','negative','capacity','positivePct','negativePct','price'])for(let i=0;i<r[key].length;i++)r[key][i]/=sel.count;
    r.bindPositivePct=Float64Array.from(r.bindPositive,v=>100*v/sel.count);r.bindNegativePct=Float64Array.from(r.bindNegative,v=>100*v/sel.count);
    return r;
  }
  // Per CNE and direction: scenario minus reference, matched by line ID (NaN when the reference lacks the CNE).
  function difference(a,b,ma,mb){
    const ri=new Map(mb.cnes.map((id,i)=>[id,i])),n=ma.cnes.length,d={refIndex:new Int32Array(n).fill(-1)},keys=['positive','negative','positivePct','negativePct'];
    // Binding counts differ only where both scenarios carry binding_ram data; NaN otherwise.
    const bkeys=['bindPositive','bindNegative','bindPositivePct','bindNegativePct'];for(const k of bkeys)d[k]=new Float64Array(n).fill(NaN);
    if(a.hasBinding&&b.hasBinding)keys.push(...bkeys);
    for(const k of keys)d[k]=new Float64Array(n).fill(NaN);
    ma.cnes.forEach((id,i)=>{const j=ri.get(id);if(j===undefined)return;d.refIndex[i]=j;for(const k of keys)d[k][i]=a[k][i]-b[k][j];});
    return d;
  }
  // Difference colour scale follows the arrows visible under the current arrow selection.
  function fitDiffLimit(){
    let m=0;
    meta().cnes.forEach((_,i)=>{for(const positive of [true,false])if(arrowVisible(i,positive))m=Math.max(m,Math.abs(values.diff[metricKey(positive)][i]));});
    return m||1;
  }
  // Fixed scale: quantile of |hourly difference| over all common timesteps of the scenario pair,
  // restricted per hour to the arrows the current selection would show (binding flags of the selected scenario).
  const diffScaleCache=new Map();
  function fixedDiffLimit(){
    // Hourly binding differences are only -1/0/+1, so the fixed binding scale is the whole selection.
    if(bindMetric())return state.unit==='mw'?values.count:100;
    const scope=state.scope,focus=scope==='focus'?state.focus:'',cacheKey=`${state.scenario}|${state.reference}|${state.unit}|${scope}|${focus}`;
    if(diffScaleCache.has(cacheKey))return diffScaleCache.get(cacheKey);
    const pa=packet,pb=refPacket,ma=meta(),mb=refMeta(),na=ma.cnes.length,nb=mb.cnes.length,ri=new Map(mb.cnes.map((id,i)=>[id,i])),ti=new Map(mb.times.map((t,i)=>[t,i])),pairs=[],out=[],pct=state.unit!=='mw';
    ma.cnes.forEach((id,i)=>{const j=ri.get(id);if(j!==undefined&&(!focus||id===focus))pairs.push([i,j]);});
    ma.times.forEach((t,ta)=>{const tb=ti.get(t);if(tb===undefined)return;for(const [i,j] of pairs){const ka=ta*na+i,kb=tb*nb+j,flag=pa.binding?pa.binding[ka]:0;
      if(scope==='binding-both'&&!flag)continue;
      for(const [k,bit] of [['positive',1],['negative',2]]){if(scope==='binding'&&!(flag&bit))continue;
        out.push(Math.abs(pct?100*pa[k][ka]/pa.capacity[ka]-100*pb[k][kb]/pb.capacity[kb]:pa[k][ka]-pb[k][kb]));}}});
    const q=D.scales.ramQuantile??1;let r=1;
    if(out.length){const x=Float64Array.from(out).sort();r=x[Math.min(x.length-1,Math.max(0,Math.ceil(q*x.length)-1))]||1;}
    diffScaleCache.set(cacheKey,r);return r;
  }
  const bindingScope=()=>state.scope==='binding'||state.scope==='binding-both';
  const isBinding=(i,positive)=>{const k=positive?'bindPositive':'bindNegative';if(values[k][i]>0)return true;
    // Comparing binding counts: a CNE binding only in the reference must stay visible too.
    if(bindMetric()&&diffMode()&&values.ref&&values.ref.hasBinding){const j=values.diff.refIndex[i];return j>=0&&values.ref[k][j]>0;}
    return false;};
  const bindingText=(n,total=values.count)=>state.mode==='single'?(n?'binding':'not binding'):`binding in ${fmt(n,0)} of ${fmt(total,0)} timesteps`;
  // Arrows drawn under the current arrow selection; also the set the difference colour scale adapts to.
  function arrowVisible(i,positive){
    if(state.scope==='focus'&&meta().cnes[i]!==state.focus)return false;
    if(state.scope==='binding'&&!isBinding(i,positive))return false;
    if(state.scope==='binding-both'&&!isBinding(i,true)&&!isBinding(i,false))return false;
    return !diffMode()||Number.isFinite(values.diff[metricKey(positive)][i]);
  }
  // Binding filters need binding_ram data for the shown scenario; otherwise fall back to all CNEs.
  function syncScope(){
    for(const o of $('line-scope').options)if(o.value.startsWith('binding'))o.disabled=!values.hasBinding;
    if(!values.hasBinding&&bindingScope()){state.scope='all';$('line-scope').value='all';}
    // Binding counts need binding_ram data for the shown scenario (and the reference when comparing).
    const canBind=values.hasBinding&&(!diffMode()||!!(values.ref&&values.ref.hasBinding));
    $('metric').querySelector('option[value="binding"]').disabled=!canBind;
    if(!canBind&&bindMetric()){state.metric='ram';$('metric').value='ram';}
    syncUnitLabels();
  }
  function syncUnitLabels(){
    const u=$('ram-unit');$('ram-unit-label').textContent=bindMetric()?'Binding values':'RAM values';
    u.options[0].textContent=bindMetric()?'Number of timesteps':'MW';u.options[1].textContent=bindMetric()?'% of selected timesteps':'% of line capacity';
    $('diff-scale').querySelector('option[value="fixed"]').textContent=bindMetric()?'Fixed: whole selection (all vs. no timesteps binding)':`Fixed across timesteps (${quantileText()} of hourly differences)`;
  }
  function chooseFocus(id){state.focus=id||null;$('focus').value=state.focus??'';if(state.focus===null&&state.scope==='focus'){state.scope='all';$('line-scope').value='all';}$('line-scope').querySelector('option[value="focus"]').disabled=state.focus===null;hideTooltip();render();}
  function updateFocus(){
    if(!meta().cnes.includes(state.focus))state.focus=null;$('focus').replaceChildren();
    option($('focus'),'','No line selected');
    meta().cnes.forEach(id=>{const l=lineById.get(id);option($('focus'),id,`${id} (${D.nodes[l.from].zone}/${D.nodes[l.to].zone})`);});$('focus').value=state.focus??'';
    $('line-scope').querySelector('option[value="focus"]').disabled=state.focus===null;
    if(state.focus===null&&state.scope==='focus'){state.scope='all';$('line-scope').value='all';}
  }
  async function updateData(){
    const token=++version;loading=true;$('export-view').disabled=true;hideTooltip();svg.style.opacity='.35';delete svg.dataset.ready;
    $('load-status').classList.remove('error');$('load-status').textContent='Reading saved results…';
    try{
      const sel=selection();const p=await readScenario(state.scenario),pr=diffMode()?await readScenario(state.reference):null;await fontsReady;if(token!==version)return;
      let referenceIndices=null;
      if(pr){
        const lookup=new Map(refMeta().times.map((t,i)=>[t,i]));
        sel.indices=sel.indices.filter(i=>lookup.has(meta().times[i]));
        if(!sel.indices.length)throw new Error('No common saved timesteps for these scenarios in this selection.');
        sel.count=sel.indices.length;sel.missing=sel.end-sel.start+1-sel.count;
        referenceIndices=sel.indices.map(i=>lookup.get(meta().times[i]));
      }
      const v=aggregate(p,sel);
      if(pr){
        v.ref=aggregate(pr,{...sel,indices:referenceIndices},refMeta());v.diff=difference(v,v.ref,meta(),refMeta());
      }
      packet=p;refPacket=pr;values=v;updateFocus();syncScope();state.time=sel.start;state.start=sel.start;state.end=sel.end;
      $('time-slider').value=Math.max(0,D.times.indexOf(sel.start));
      const idx=D.times.indexOf(sel.start);$('previous-time').disabled=idx<=0;$('next-time').disabled=idx<0||idx===D.times.length-1;
      $('load-status').textContent=`${state.mode==='single'?'Model timestep '+sel.start:'Mean of '+fmt(sel.count,0)+(diffMode()?' common saved timesteps':' saved timesteps')}${sel.missing?'; '+fmt(sel.missing,0)+' missing indices excluded':''}.${values.hasBinding?'':' Binding filters unavailable: provide matching binding_ram data.'}`;
      loading=false;svg.style.opacity='1';$('export-view').disabled=false;render();
    }catch(e){if(token!==version)return;values=null;loading=false;$('load-status').classList.add('error');$('load-status').textContent=e.message;svg.dataset.error=e.message;$('selected-values').replaceChildren();$('price-table').replaceChildren();}
  }
  E('rect',{width:1120,height:920,fill:'white'});
  const defs=E('defs');E('rect',{x:P.x,y:P.y,width:P.w,height:P.h},E('clipPath',{id:'map-clip'},defs));
  const pg=E('linearGradient',{id:'price-gradient'},defs);[0,.5,1].forEach(t=>E('stop',{offset:`${100*t}%`,'stop-color':priceColor(D.scales.priceMin+t*(D.scales.priceMax-D.scales.priceMin))},pg));
  const dg=E('linearGradient',{id:'ram-diff-gradient'},defs);PRGN.forEach((c,i)=>E('stop',{offset:`${100*i/(PRGN.length-1)}%`,'stop-color':`rgb(${c.join(',')})`},dg));
  const rg=E('linearGradient',{id:'ram-gradient'},defs);VIRIDIS.forEach((c,i)=>E('stop',{offset:`${100*i/(VIRIDIS.length-1)}%`,'stop-color':`rgb(${c.join(',')})`},rg));
  T(48,35,'Remaining available margin & day-ahead prices',22,{'font-weight':'bold'});
  const subtitle=T(48,60,'',13),timeTitle=T(48,84,'',14,{'font-weight':'bold'});
  const plot=E('g',{'clip-path':'url(#map-clip)'});E('rect',{x:P.x,y:P.y,width:P.w,height:P.h,fill:'#edf3f7'},plot);
  const land=E('g',{},plot),gridGroup=E('g',{'pointer-events':'none'},plot),network=E('g',{},plot),arrows=E('g',{},plot),nodes=E('g',{},plot),lineLabels=E('g',{'pointer-events':'none'},plot),priceLabels=E('g',{},plot);
  const lonRange=[Math.min(...D.nodes.map(n=>n.lon))-25,Math.max(...D.nodes.map(n=>n.lon))+25],latRange=[Math.min(...D.nodes.map(n=>n.lat))-15,Math.max(...D.nodes.map(n=>n.lat))+15];
  const countries=JSON.parse($('map-geography').textContent).features.map(f=>({properties:f.properties,polygons:(f.geometry.type==='Polygon'?[f.geometry.coordinates]:f.geometry.coordinates).filter(poly=>{const x=poly[0].map(p=>p[0]),y=poly[0].map(p=>p[1]);return Math.max(...x)>=lonRange[0]&&Math.min(...x)<=lonRange[1]&&Math.max(...y)>=latRange[0]&&Math.min(...y)<=latRange[1];})})).filter(f=>f.polygons.length);
  const zoneForCountry=f=>{const k=[f.properties.ISO_A2,f.properties.ISO_A2_EH,f.properties.ADM0_A3,f.properties.ISO_A3].find(k=>countryZone.has(k));return k===undefined?undefined:countryZone.get(k);};
  const landPaths=countries.map(c=>{const el=E('path',{stroke:'#aab8c4','stroke-width':.8,'fill-rule':'evenodd'},land),zi=zoneForCountry(c);if(zi!==undefined)el.dataset.zone=D.zones[zi].id;el.addEventListener('pointermove',ev=>{if(values&&zi!==undefined)showTooltip(ev,[`${zoneName(D.zones[zi])} day-ahead price`,`${fmt(values.price[zi])} EUR/MWh`,period()]);});el.addEventListener('pointerleave',hideTooltip);return el;});
  E('rect',{x:P.x,y:P.y,width:P.w,height:P.h,fill:'none',stroke:'#c3ced8'},svg);
  const ramTitle=T(48,805,'',14,{'font-weight':'bold'});const ramLegend=T(48,826,'',12);const ramBar=E('rect',{x:48,y:840,width:340,height:12,fill:'url(#ram-gradient)'});const ramLegendMin=T(48,873,'0',12),ramLegendMid=T(218,873,'',12,{'text-anchor':'middle'});const ramLegendMax=T(388,873,'',12,{'text-anchor':'end'});
  T(580,805,'Zonal day-ahead price [EUR/MWh]',14,{'font-weight':'bold'});T(580,826,'Country fill, coloured nodes and zone labels',12);E('rect',{x:580,y:840,width:492,height:12,fill:'url(#price-gradient)'});T(580,873,fmt(D.scales.priceMin),12);T(1072,873,fmt(D.scales.priceMax),12,{'text-anchor':'end'});
  const footNote=T(48,901,'',11,{fill:'#687587'});
  const tooltip=$('tooltip');
  function showTooltip(ev,lines){if(drag||loading)return;tooltip.textContent=lines.join('\n');tooltip.style.display='block';tooltip.style.left=`${Math.max(8,Math.min(ev.clientX+15,innerWidth-365))}px`;tooltip.style.top=`${Math.max(8,Math.min(ev.clientY+15,innerHeight-tooltip.offsetHeight-10))}px`;}
  function hideTooltip(){tooltip.style.display='none';}
  function period(){return state.mode==='single'?`Model timestep ${values.start}`:`Mean over timesteps ${values.start}–${values.end} (n = ${values.count})`;}
  const pairs=new Map();D.lines.forEach(l=>{const key=[l.from,l.to].sort((a,b)=>a-b).join(':');if(!pairs.has(key))pairs.set(key,[]);pairs.get(key).push(l.id);});
  const lane=new Map();for(const ids of pairs.values())ids.forEach((id,i)=>lane.set(id,(i-(ids.length-1)/2)*22));
  function curve(l,positive){
    const from=positive?l.positiveFrom:l.positiveTo,to=positive?l.positiveTo:l.positiveFrom,a=point(positions[from]),b=point(positions[to]),dx=b[0]-a[0],dy=b[1]-a[1],len=Math.hypot(dx,dy)||1;
    const off=lane.get(l.id)*(from<to?1:-1)*strokeScale+Math.min(8*strokeScale,.3*len),c=[(a[0]+b[0])/2-dy/len*off,(a[1]+b[1])/2+dx/len*off];
    const at=t=>[(1-t)**2*a[0]+2*(1-t)*t*c[0]+t*t*b[0],(1-t)**2*a[1]+2*(1-t)*t*c[1]+t*t*b[1]];
    return {d:`M${a}Q${c} ${b}`,at,len,tangent:t=>[2*(1-t)*(c[0]-a[0])+2*t*(b[0]-c[0]),2*(1-t)*(c[1]-a[1])+2*t*(b[1]-c[1])]};
  }
  function row(parent,label,value){const tr=document.createElement('tr'),a=document.createElement('td'),b=document.createElement('td');a.textContent=label;b.textContent=value;tr.append(a,b);parent.append(tr);}
  function grid(){
    gridGroup.replaceChildren();const [left,bottom]=inv(view.cx-view.w/2,view.cy-view.h/2),[right,top]=inv(view.cx+view.w/2,view.cy+view.h/2),step=right-left>15?5:right-left>7?2:1;
    for(let lon=Math.ceil(left/step)*step;lon<right;lon+=step){const x=point(merc(lon,0))[0];E('line',{x1:x,x2:x,y1:P.y,y2:P.y+P.h,stroke:'#b8c6cf','stroke-opacity':.5,'stroke-width':.6,'stroke-dasharray':'3 5'},gridGroup);T(x,P.y+P.h-8,`${lon}°E`,10,{'text-anchor':'middle',fill:'#637285'},gridGroup);}
    for(let lat=Math.ceil(bottom/step)*step;lat<top;lat+=step){const y=point(merc(0,lat))[1];E('line',{x1:P.x,x2:P.x+P.w,y1:y,y2:y,stroke:'#b8c6cf','stroke-opacity':.5,'stroke-width':.6,'stroke-dasharray':'3 5'},gridGroup);T(P.x+6,y-4,`${lat}°N`,10,{fill:'#637285'},gridGroup);}
  }
  function render(){
    if(!values||loading)return;delete svg.dataset.error;nodeScale=densityScale();strokeScale=nodeScale*state.lineWidth;
    if(diffMode())values.diffLimit=state.diffScale==='fixed'?fixedDiffLimit():fitDiffLimit();
    subtitle.textContent=meta().label;subtitle.setAttribute('font-size',13);if(subtitle.getComputedTextLength()>1024)subtitle.setAttribute('font-size',Math.max(9,13*1024/subtitle.getComputedTextLength()));
    const bindingCount=values.hasBinding?meta().cnes.filter((_,i)=>isBinding(i,true)||isBinding(i,false)).length:0;
    const plural=bindingCount===1?'':'s';
    // At one timestep a binding count is just binding/not binding, so the title names the timestep instead of a unit.
    if(bindMetric()&&state.mode==='single')timeTitle.textContent=diffMode()?`Difference in binding CNEs at timestep ${values.start} compared to ${refMeta().label}`:`Binding CNEs at timestep ${values.start}`;
    else timeTitle.textContent=ramName()+(bindingScope()?(state.mode==='single'?` on ${bindingCount} binding CNE${plural}`:` on ${bindingCount} CNE${plural} binding at least once`):'');$('page-context').textContent=`${D.scenarios.length} scenarios, ${D.times.length.toLocaleString()} model timesteps, ${D.zones.length} zones${mergedNote}`;
    landPaths.forEach((el,i)=>{el.setAttribute('d',countries[i].polygons.map(p=>p.map(pathRing).join('')).join(''));const zi=zoneForCountry(countries[i]);el.setAttribute('fill',zi===undefined?'#f7f8f9':priceColor(values.price[zi]));el.setAttribute('fill-opacity',zi===undefined?1:.58);if(zi!==undefined)el.dataset.price=values.price[zi];});grid();
    network.replaceChildren();arrows.replaceChildren();nodes.replaceChildren();lineLabels.replaceChildren();priceLabels.replaceChildren();
    D.lines.forEach(l=>E('path',{d:curve(l,true).d,fill:'none',stroke:'#7e909d','stroke-width':.65,'stroke-opacity':.65},network));
    meta().cnes.forEach((id,i)=>{
      const l=lineById.get(id);if(!arrowVisible(i,true)&&!arrowVisible(i,false))return;
      for(const positive of [true,false]){
        if(!arrowVisible(i,positive))continue;
        const key=positive?'positive':'negative',uk=metricKey(positive),diff=diffMode(),v=diff?values.diff[uk][i]:values[uk][i];
        // Never-binding arrows are light grey so that the binding ones stand out.
        const c=curve(l,positive),color=diff?diffColor(v):bindMetric()&&v===0?'#c3ccd4':ramColor(v),base=1.2+5*Math.sqrt(diff?Math.abs(diffShare(v)):ramShare(v)),w=base*strokeScale,selected=id===state.focus;
        const group=E('g',{'data-line':id,'data-direction':key,'data-value':v,'data-mw':values[key][i],'data-from':D.nodes[positive?l.positiveFrom:l.positiveTo].id,'data-to':D.nodes[positive?l.positiveTo:l.positiveFrom].id},arrows);
        if(!diff||selected)E('path',{d:c.d,fill:'none',stroke:'white','stroke-width':w+(selected?3:1.4)*Math.min(1,strokeScale),'stroke-opacity':selected?1:.75,'stroke-linecap':'round'},group);
        E('path',{d:c.d,fill:'none',stroke:color,'stroke-width':w,'stroke-linecap':'round','data-ram-path':id},group);
        const t=.61,[x,y]=c.at(t),[dx,dy]=c.tangent(t),angle=Math.atan2(dy,dx)*180/Math.PI,head=Math.min((7+base*.6)*Math.max(.5,strokeScale),.35*c.len);
        // Arrowheads only where they fit: lines of at least 20 px on screen, or the inspected line.
        if(c.len>=20||selected)E('path',{d:`M${head/2},0 L${-head/2},${head*.6} L${-head/2},${-head*.6} Z`,transform:`translate(${x},${y}) rotate(${angle})`,fill:color,stroke:'white','stroke-width':.6*Math.min(1,strokeScale),'data-arrowhead':key},group);
        const hit=E('path',{d:c.d,fill:'none',stroke:'transparent','stroke-width':Math.max(6,9*Math.min(1,strokeScale),w+3),'data-hit-line':id},group);
        hit.addEventListener('click',()=>{if(!dragged)chooseFocus(id);});hit.addEventListener('pointerleave',hideTooltip);
        hit.addEventListener('pointermove',ev=>showTooltip(ev,[`${id}: ${group.dataset.from} → ${group.dataset.to}`,`${positive?'RAM_POS':'−RAM_NEG'}: ${fmt(values[key][i])} MW`,`${fmt(values[key+'Pct'][i])}% of capacity`,...(diff?[`${refMeta().label}: ${fmt(values.ref[key][values.diff.refIndex[i]])} MW (${fmt(values.ref[key+'Pct'][values.diff.refIndex[i]])}% of capacity)`,`Difference: ${signed(values.diff[key][i])} MW (${signed(values.diff[key+'Pct'][i])} percentage points)`]:[]),...(values.hasBinding?[`FB constraint ${bindingText((positive?values.bindPositive:values.bindNegative)[i])}`]:[]),...(diff&&bindMetric()?[`${refMeta().label}: ${bindingText(values.ref[positive?'bindPositive':'bindNegative'][values.diff.refIndex[i]],values.ref.count)}`,`Binding difference: ${signed(values.diff[positive?'bindPositive':'bindNegative'][i],0)} timesteps (${signed(values.diff[positive?'bindPositivePct':'bindNegativePct'][i])} percentage points)`]:[]),period(),'Click to inspect both directions']));
      }
      if(state.lineLabels||id===state.focus){const [x,y]=curve(l,true).at(.43);T(x,y-6,id,11,{'text-anchor':'middle','paint-order':'stroke',stroke:'white','stroke-width':3,'font-weight':'bold'},lineLabels);}
    });
    D.nodes.forEach((n,i)=>{const [x,y]=point(positions[i]),price=values.price[zoneIndex.get(n.zone)],el=E('circle',{cx:x,cy:y,r:Math.max(1.5,3.1*nodeScale),fill:priceColor(price),stroke:'white','stroke-width':.8*nodeScale,'data-node':n.id},nodes);el.addEventListener('pointermove',ev=>showTooltip(ev,[`${n.id} (${n.zone})`,`Zonal price: ${fmt(price)} EUR/MWh`]));el.addEventListener('pointerleave',hideTooltip);if(state.nodeLabels)T(x+5,y-5,n.id,10,{'paint-order':'stroke',stroke:'white','stroke-width':3},lineLabels);});
    drawPriceLabels();
    const grey='Thin grey connections are outside the current arrow selection.';
    if(diffMode()&&bindMetric()){
      const lim=values.diffLimit,fixed=state.diffScale==='fixed',d=state.unit==='mw'||lim>=10?0:1;
      ramTitle.textContent=`Binding difference to ${refMeta().label}`+(state.unit==='mw'?' [timesteps]':' [percentage points of timesteps]');
      ramLegend.textContent='Purple: binds less often than reference; green: binds more often';ramBar.setAttribute('fill','url(#ram-diff-gradient)');
      ramLegendMin.textContent=`−${fmt(lim,d)}`;ramLegendMid.textContent='0';ramLegendMax.textContent=`+${fmt(lim,d)}`;
      footNote.textContent=(fixed?'Difference scale spans the whole selection (binding in every timestep vs. none). ':'')+grey;
    }else if(diffMode()){
      const lim=values.diffLimit,fixed=state.diffScale==='fixed',d=lim<10?1:0;
      ramTitle.textContent=`RAM difference to ${refMeta().label}`+(state.unit==='mw'?' [MW]':' [percentage points of line capacity]');
      ramLegend.textContent='Purple: less RAM than reference; green: more RAM';ramBar.setAttribute('fill','url(#ram-diff-gradient)');
      ramLegendMin.textContent=`${fixed?'≤ ':''}−${fmt(lim,d)}`;ramLegendMid.textContent='0';ramLegendMax.textContent=`${fixed?'≥ ':''}+${fmt(lim,d)}`;
      const shown={all:'all CNE arrows',focus:'the inspected line',binding:'binding constraints','binding-both':'binding CNEs'}[state.scope];
      footNote.textContent=(fixed?`Difference scale: ${quantileText()} of hourly differences over ${shown} for this scenario pair. `:'Difference scale fitted to the largest difference among the arrows shown. ')+grey;
    }else if(bindMetric()){
      ramTitle.textContent='FB constraint binding'+bindUnit();
      ramLegend.textContent='Arrow width and colour; light grey: never binding in the selection';ramBar.setAttribute('fill','url(#ram-gradient)');
      ramLegendMin.textContent='0';ramLegendMid.textContent='';ramLegendMax.textContent=state.unit==='mw'?fmt(values.count,0):'100';
      footNote.textContent='Scale spans the selected timesteps. Binding recomputed ex post by binding_ram. '+grey;
    }else{
      ramTitle.textContent=state.unit==='mw'?'RAM [MW]':'RAM relative to line capacity [%]';
      ramLegend.textContent=`Arrow width and colour${ramCapped()?`, saturating at the ${quantileText()} of hourly values`:''}`;ramBar.setAttribute('fill','url(#ram-gradient)');
      ramLegendMin.textContent='0';ramLegendMid.textContent='';ramLegendMax.textContent=`${ramCapped()?'≥ ':''}${fmt(ramLimit(),0)}`;
      footNote.textContent='Fixed scales across all scenarios and timesteps. '+grey;
    }
    footNote.setAttribute('font-size',11);if(footNote.getComputedTextLength()>1024)footNote.setAttribute('font-size',11*1024/footNote.getComputedTextLength());
    for(const [label,width,size] of [[timeTitle,1024,14],[ramTitle,500,14],[ramLegend,500,12],[footNote,1024,11]]){
      label.setAttribute('font-size',size);const length=label.getComputedTextLength();if(length>width)label.setAttribute('font-size',size*width/length);
    }
    $('selected-values').replaceChildren();
    if(state.focus===null){$('selected-title').textContent='No line selected';}
    else{
    const fi=meta().cnes.indexOf(state.focus),l=lineById.get(state.focus),a=D.nodes[l.positiveFrom],b=D.nodes[l.positiveTo];
    $('selected-title').textContent=`${state.focus} (${a.zone}/${b.zone})`;$('selected-values').replaceChildren();
    row($('selected-values'),'Positive direction',`${a.id} → ${b.id}`);row($('selected-values'),'RAM_POS',`${fmt(values.positive[fi])} MW`);row($('selected-values'),'RAM_POS / capacity',`${fmt(values.positivePct[fi])}%`);
    row($('selected-values'),'Negative direction',`${b.id} → ${a.id}`);row($('selected-values'),'−RAM_NEG',`${fmt(values.negative[fi])} MW`);row($('selected-values'),'−RAM_NEG / capacity',`${fmt(values.negativePct[fi])}%`);row($('selected-values'),state.mode==='single'?'Line capacity':'Mean line capacity',`${fmt(values.capacity[fi])} MW`);
    if(diffMode()){row($('selected-values'),`RAM_POS difference to ${refMeta().label}`,`${signed(values.diff.positive[fi])} MW`);row($('selected-values'),`−RAM_NEG difference to ${refMeta().label}`,`${signed(values.diff.negative[fi])} MW`);}
    if(values.hasBinding){row($('selected-values'),'FB constraint (positive)',bindingText(values.bindPositive[fi]));row($('selected-values'),'FB constraint (negative)',bindingText(values.bindNegative[fi]));}
    if(diffMode()&&values.hasBinding&&values.ref.hasBinding){row($('selected-values'),`Binding difference (positive) to ${refMeta().label}`,`${signed(values.diff.bindPositive[fi],0)} timesteps`);row($('selected-values'),`Binding difference (negative) to ${refMeta().label}`,`${signed(values.diff.bindNegative[fi],0)} timesteps`);}
    }
    $('price-table').replaceChildren();D.zones.forEach((z,i)=>row($('price-table'),zoneName(z),fmt(values.price[i])));
    Object.assign(svg.dataset,{ready:'true',scenario:meta().id,mode:state.mode,start:values.start,end:values.end,count:values.count,focus:state.focus??'',metric:state.metric,unit:state.unit,scope:state.scope,reference:diffMode()?refMeta().id:'',diffScale:state.diffScale});
  }
  function drawPriceLabels(){
    if(!state.priceLabels)return;
    const labels=D.zones.map((z,i)=>{const p=point(merc(z.lon,z.lat));return {z,i,anchor:p,x:p[0],y:p[1]};}).filter(p=>p.x>P.x&&p.x<P.x+P.w&&p.y>P.y&&p.y<P.y+P.h);
    // Small collision relaxation keeps nearby zones readable; leader lines retain the anchors.
    for(let iter=0;iter<50;iter++){for(let i=0;i<labels.length;i++)for(let j=i+1;j<labels.length;j++){const a=labels[i],b=labels[j],dx=b.x-a.x,dy=b.y-a.y;if(Math.abs(dx)<66&&Math.abs(dy)<33){const push=(33-Math.abs(dy))/2+.3,sign=dy>=0?1:-1;a.y-=push*sign;b.y+=push*sign;}}for(const p of labels){p.x=Math.max(P.x+34,Math.min(P.x+P.w-34,p.x));p.y=Math.max(P.y+17,Math.min(P.y+P.h-17,p.y));}}
    labels.forEach(p=>{const price=values.price[p.i],g=E('g',{'data-zone-label':p.z.id,'data-price':price},priceLabels);E('line',{x1:p.anchor[0],y1:p.anchor[1],x2:p.x,y2:p.y,stroke:'#617689','stroke-width':.8},g);const box=E('rect',{y:p.y-16,height:30,rx:3,fill:'white','fill-opacity':.95,stroke:priceColor(price),'stroke-width':1.5},g),id=T(p.x,p.y-4,zoneName(p.z),12,{'text-anchor':'middle','font-weight':'bold'},g),val=T(p.x,p.y+10,fmt(price),13,{'text-anchor':'middle'},g);
      // Box hugs the wider text line (4 px padding); estimate if the text cannot be measured.
      const bw=Math.max(id.getComputedTextLength()||7.5*zoneName(p.z).length,val.getComputedTextLength()||7.5*fmt(price).length)+8;box.setAttribute('x',p.x-bw/2);box.setAttribute('width',bw);g.addEventListener('pointermove',ev=>showTooltip(ev,[`${zoneName(p.z)}: ${fmt(price)} EUR/MWh`,period()]));g.addEventListener('pointerleave',hideTooltip);});
  }
  function svgPoint(ev){const p=svg.createSVGPoint();p.x=ev.clientX;p.y=ev.clientY;const q=p.matrixTransform(svg.getScreenCTM().inverse());return [q.x,q.y];}
  const inPlot=p=>p[0]>=P.x&&p[0]<=P.x+P.w&&p[1]>=P.y&&p[1]<=P.y+P.h;
  function zoom(f,at=[P.x+P.w/2,P.y+P.h/2]){const next=Math.max(initial.w/30,Math.min(initial.w*2.5,view.w*f));f=next/view.w;const mx=view.cx+(at[0]-P.x-P.w/2)/P.w*view.w,my=view.cy-(at[1]-P.y-P.h/2)/P.h*view.h;view.cx=mx+(view.cx-mx)*f;view.cy=my+(view.cy-my)*f;view.w*=f;view.h*=f;hideTooltip();render();}
  svg.addEventListener('wheel',ev=>{const p=svgPoint(ev);if(inPlot(p)){ev.preventDefault();zoom(Math.exp(Math.sign(ev.deltaY)*.14),p);}},{passive:false});
  svg.addEventListener('pointerdown',ev=>{if(ev.button!==0||!inPlot(svgPoint(ev)))return;drag={p:svgPoint(ev),cx:view.cx,cy:view.cy,id:ev.pointerId};dragged=false;});
  svg.addEventListener('pointermove',ev=>{if(!drag)return;const p=svgPoint(ev),dx=p[0]-drag.p[0],dy=p[1]-drag.p[1];if(!dragged&&Math.abs(dx)+Math.abs(dy)>4){dragged=true;svg.setPointerCapture(drag.id);}if(!dragged)return;view.cx=drag.cx-dx/P.w*view.w;view.cy=drag.cy+dy/P.h*view.h;hideTooltip();if(!renderPending){renderPending=true;requestAnimationFrame(()=>{renderPending=false;render();});}});
  const stopDrag=()=>{drag=null;setTimeout(()=>{dragged=false;},0);};svg.addEventListener('pointerup',stopDrag);svg.addEventListener('pointercancel',stopDrag);
  $('zoom-in').onclick=()=>zoom(.8);$('zoom-out').onclick=()=>zoom(1.25);$('reset-view').onclick=()=>{Object.assign(view,initial);render();};
  $('scenario').onchange=()=>{state.scenario=Number($('scenario').value);updateData();};
  $('time-mode').onchange=()=>{state.mode=$('time-mode').value;$('single-controls').hidden=state.mode!=='single';$('range-controls').hidden=state.mode!=='average';updateData();};
  for(const id of ['timestep','range-start','range-end'])$(id).onchange=updateData;
  $('time-slider').oninput=()=>{$('timestep').value=D.times[Number($('time-slider').value)];updateData();};
  $('previous-time').onclick=()=>{$('timestep').value=D.times[Math.max(0,D.times.indexOf(Number($('timestep').value))-1)];updateData();};
  $('next-time').onclick=()=>{$('timestep').value=D.times[Math.min(D.times.length-1,D.times.indexOf(Number($('timestep').value))+1)];updateData();};
  $('full-range').onclick=()=>{$('range-start').value=meta().times[0];$('range-end').value=meta().times.at(-1);updateData();};
  $('focus').onchange=()=>chooseFocus($('focus').value);
  $('reference').onchange=()=>{state.reference=Number($('reference').value);$('diff-scale-field').hidden=!diffMode();updateData();};
  $('diff-scale').onchange=()=>{state.diffScale=$('diff-scale').value;render();};
  for(const [id,key] of [['ram-unit','unit'],['line-scope','scope']])$(id).onchange=()=>{state[key]=$(id).value;render();};
  $('metric').onchange=()=>{state.metric=$('metric').value;syncUnitLabels();render();};
  for(const [id,key] of [['price-labels','priceLabels'],['line-labels','lineLabels'],['node-labels','nodeLabels']])$(id).onchange=()=>{state[key]=$(id).checked;render();};
  let widthTimer=0;$('line-width').addEventListener('input',()=>{state.lineWidth=Number($('line-width').value)/100;$('line-width-value').textContent=`${$('line-width').value}%`;clearTimeout(widthTimer);widthTimer=setTimeout(()=>{hideTooltip();render();},40);});
  // The builder's line_width keyword sets the slider's starting value (default 100 %).
  $('line-width').value=String(Math.round(100*state.lineWidth));$('line-width-value').textContent=`${Math.round(100*state.lineWidth)}%`;
  function exportSvg(){
    const clone=svg.cloneNode(true);clone.setAttribute('xmlns',NS);clone.setAttribute('width','1120');clone.setAttribute('height','920');clone.style.opacity='1';
    const fs=E('style',{},clone.querySelector('defs'));fs.textContent=`@font-face{font-family:NetworkMapFont;src:url(data:font/ttf;base64,${fontData.regular})}@font-face{font-family:NetworkMapFont;font-weight:bold;src:url(data:font/ttf;base64,${fontData.bold})}`;
    clone.querySelectorAll('[data-hit-line]').forEach(e=>e.remove());
    const metadata=E('metadata',{},clone);metadata.textContent=JSON.stringify({scenario:meta().id,mode:state.mode,start:values.start,end:values.end,sampleCount:values.count,missingIndices:values.missing,metric:state.metric,ramUnit:unit(),focus:state.focus,arrowScope:state.scope,reference:diffMode()?refMeta().id:null,differenceScale:diffMode()?{mode:state.diffScale,limit:values.diffLimit,arrowScope:state.scope}:null,bindingSource:D.bindingSource,viewport:view,aggregation:D.aggregation});
    return '<?xml version="1.0" encoding="UTF-8"?>\n'+new XMLSerializer().serializeToString(clone);
  }
  function download(blob,name){const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(url),2000);}
  $('export-view').onclick=async()=>{
    if(loading||!values)return;const button=$('export-view'),format=$('export-format').value;button.disabled=true;$('status').textContent='Preparing current view…';
    try{
      const source=exportSvg(),name=`ram_price_${meta().id}${diffMode()?'_vs_'+refMeta().id:''}_${state.metric}_${state.mode}_t${values.start}-${values.end}_${state.unit}`.replace(/[<>:"/\\|?*]/g,'_');
      if(format==='svg')download(new Blob([source],{type:'image/svg+xml;charset=utf-8'}),name+'.svg');
      else if(format==='png'){
        const url=URL.createObjectURL(new Blob([source],{type:'image/svg+xml;charset=utf-8'})),img=new Image();
        try{await new Promise((resolve,reject)=>{img.onload=resolve;img.onerror=()=>reject(new Error('PNG rendering failed'));img.src=url;});const c=document.createElement('canvas');c.width=3360;c.height=2760;c.getContext('2d').drawImage(img,0,0,c.width,c.height);const blob=await new Promise(resolve=>c.toBlob(resolve,'image/png'));if(!blob)throw new Error('PNG export failed');download(blob,name+'.png');}finally{URL.revokeObjectURL(url);}
      }else{
        const doc=new window.jspdf.jsPDF({orientation:'landscape',unit:'pt',format:[840,690],compress:true});
        doc.addFileToVFS('NetworkMap-Regular.ttf',fontData.regular);doc.addFont('NetworkMap-Regular.ttf','NetworkMapFont','normal');doc.addFileToVFS('NetworkMap-Bold.ttf',fontData.bold);doc.addFont('NetworkMap-Bold.ttf','NetworkMapFont','bold');
        const el=new DOMParser().parseFromString(source,'image/svg+xml').documentElement;
        el.querySelectorAll('text[paint-order="stroke"]').forEach(t=>{const outline=t.cloneNode(true);outline.setAttribute('fill','none');outline.removeAttribute('paint-order');t.parentNode.insertBefore(outline,t);t.removeAttribute('stroke');t.removeAttribute('stroke-width');t.removeAttribute('paint-order');});
        const holder=document.createElement('div');holder.style.cssText='position:fixed;left:-10000px;width:1120px';holder.append(el);document.body.append(holder);try{await doc.svg(el,{x:0,y:0,width:840,height:690});doc.setProperties({title:'RAM and day-ahead prices',subject:period()});download(doc.output('blob'),name+'.pdf');}finally{holder.remove();}
      }
      $('status').textContent=`${format.toUpperCase()} exported.`;
    }catch(e){$('status').textContent=e.message;}finally{button.disabled=loading||!values;}
  };
  updateData();
})();
