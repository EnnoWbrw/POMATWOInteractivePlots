/* Standalone SVG map. All input data and geography are embedded in the HTML. */
(() => {
  'use strict';
  const D = JSON.parse(document.getElementById('map-data').textContent);
  const scenarioMeta=D.scenarios;
  const seriesMeta=D.series;
  const fontData=JSON.parse(document.getElementById('map-fonts').textContent);
  const fontsReady=Promise.all([['regular','normal'],['bold','bold']].map(async([key,weight])=>{
    const font=new FontFace('NetworkMapFont',`url(data:font/ttf;base64,${fontData[key]})`,{weight});
    document.fonts.add(await font.load());
  }));
  let framesAtTime=[],loading=true,loadVersion=0;
  const blockCache=new Map();
  const timeLookup=seriesMeta.map(s=>new Map(s.chunks.flatMap(b=>b.times.map((t,i)=>[t,{id:b.id,index:i}]))));
  const $ = id => document.getElementById(id);
  const svg = $('figure'), NS = 'http://www.w3.org/2000/svg';
  const P = {x:58,y:112,w:1004,h:626};
  const fmt = (v, digits=2) => Number(v).toLocaleString('en-GB',{minimumFractionDigits:digits,maximumFractionDigits:digits});
  const signed = v => `${Math.abs(v)<0.0000005?'':v>0?'+':'−'}${fmt(Math.abs(v)<0.0000005?0:Math.abs(v))}`;
  const E = (tag, attrs={}, parent=svg, text=null) => {
    const el=document.createElementNS(NS,tag);
    Object.entries(attrs).forEach(([k,v])=>el.setAttribute(k,String(v)));
    if(text!==null)el.textContent=text;
    if(parent)parent.appendChild(el);
    return el;
  };
  const T = (x,y,text,size=13,attrs={},parent=svg) => E('text',{x,y,'font-family':'NetworkMapFont','font-size':size,fill:'#27374b',...attrs},parent,text);
  const merc = (lon,lat) => [6378137*lon*Math.PI/180,6378137*Math.log(Math.tan(Math.PI/4+lat*Math.PI/360))];
  const inv = (x,y) => [x/6378137*180/Math.PI,(2*Math.atan(Math.exp(y/6378137))-Math.PI/2)*180/Math.PI];
  const positions=D.nodes.map(n=>merc(n.lon,n.lat));
  const xs=positions.map(p=>p[0]),ys=positions.map(p=>p[1]);
  let iw=Math.max(10000,(Math.max(...xs)-Math.min(...xs))*1.18),ih=Math.max(10000,(Math.max(...ys)-Math.min(...ys))*1.18);
  if(iw/ih<P.w/P.h)iw=ih*P.w/P.h;else ih=iw*P.h/P.w;
  const initial={cx:(Math.max(...xs)+Math.min(...xs))/2,cy:(Math.max(...ys)+Math.min(...ys))/2,w:iw,h:ih};
  const view={...initial};
  // Dense meshes: line strokes, arrowheads and node symbols shrink with the median on-screen line
  // length (proportional below 60 px, never below 30 %); zooming in restores the full size.
  const medianLineLength=(()=>{const L=D.lines.map(l=>Math.hypot(positions[l.to][0]-positions[l.from][0],positions[l.to][1]-positions[l.from][1])/initial.w*P.w).filter(x=>x>0).sort((a,b)=>a-b);return L.length?L[L.length>>1]:Infinity;})();
  const densityScale=()=>Math.max(.3,Math.min(1,medianLineLength*initial.w/view.w/60));
  let nodeScale=1,strokeScale=1;
  const state={time:D.initialTime,scenario:D.initialScenario,market:D.initialMarketState,focus:D.lines.findIndex(l=>l.id===D.initialLine),nodeMode:'netinput',scope:'all',scale:'common',nodeLabels:false,lineLabels:false,dc:true,lineWidth:D.lineWidth??1};
  const effectLabel = s => s.market+' − shifted reference';
  const dot=(a,b)=>a.reduce((v,x,i)=>v+x*b[i],0);
  const subtract=(a,b)=>a.map((v,i)=>v-b[i]);
  const sum=a=>a.reduce((v,x)=>v+x,0);
  const rms=a=>Math.sqrt(dot(a,a)/a.length);
  const point = ([x,y]) => [P.x+(x-(view.cx-view.w/2))/view.w*P.w,P.y+((view.cy+view.h/2)-y)/view.h*P.h];
  const pathRing = ring => ring.map((p,i)=>`${i?'L':'M'}${point(merc(p[0],p[1])).map(v=>v.toFixed(2)).join(',')}`).join('')+'Z';
  const geography=JSON.parse($('map-geography').textContent);
  const lonRange=[Math.min(...D.nodes.map(n=>n.lon))-35,Math.max(...D.nodes.map(n=>n.lon))+35];
  const latRange=[Math.min(...D.nodes.map(n=>n.lat))-20,Math.max(...D.nodes.map(n=>n.lat))+20];
  const countries=geography.features.map(f=>({polygons:(f.geometry.type==='Polygon'?[f.geometry.coordinates]:f.geometry.coordinates).filter(p=>{
    const x=p[0].map(v=>v[0]),y=p[0].map(v=>v[1]);
    return Math.max(...x)>=lonRange[0]&&Math.min(...x)<=lonRange[1]&&Math.max(...y)>=latRange[0]&&Math.min(...y)<=latRange[1];
  })})).filter(c=>c.polygons.length);
  const cleanZero=v=>Math.abs(v)<1e-6?0:v;
  const visibleLine=i=>state.scope==='all'||i===state.focus;
  const mix=(a,b,t)=>a.map((v,i)=>Math.round(v+(b[i]-v)*t));
  const rgb=c=>`rgb(${c.join(',')})`;
  const diverge=(value,limit)=>{
    if(Math.abs(value)<1e-6)return '#d4dbe2';
    const t=Math.min(1,Math.abs(value)/(limit||1));
    return rgb(mix([237,241,245],value<0?[35,102,166]:[206,88,31],t));
  };
  const niceLimit=v=>{
    if(v<1e-6)return 1;
    const power=10**Math.floor(Math.log10(v));
    return Math.ceil(v/power*4)/4*power;
  };
  const selected = () => framesAtTime.find(s=>s&&s.scenarioIndex===state.scenario&&s.marketIndex===state.market);
  const nodeContribution = (s,l=state.focus) => s.error.map((v,i)=>-v*s.ptdf[l][i]);
  const dataValues=()=>{
    const s=selected(),nodes=state.nodeMode==='netinput'?s.error:nodeContribution(s);
    const compare=state.scale==='common'?framesAtTime.filter(Boolean):[s];
    const lineMax=Math.max(...compare.flatMap(sc=>sc.flowDifference.filter((_,i)=>visibleLine(i)).map(Math.abs)));
    const nodeMax=Math.max(...compare.flatMap(sc=>(state.nodeMode==='netinput'?sc.error:nodeContribution(sc)).map(Math.abs)));
    return {nodes,lines:s.flowDifference,lineLimit:niceLimit(lineMax),nodeLimit:niceLimit(nodeMax),lineZero:lineMax<1e-6,nodeZero:nodeMax<1e-6};
  };
  const option=(sel,value,label)=>{const o=document.createElement('option');o.value=value;o.textContent=label;sel.appendChild(o);};
  scenarioMeta.forEach((s,i)=>option($('scenario'),i,s.label));
  D.marketStates.forEach((s,i)=>option($('market-state'),i,s.label));
  $('market-state').value=String(state.market);
  D.times.forEach(t=>option($('timestep'),t,fmt(t,0)));
  $('timestep').value=String(state.time);
  $('scenario').value=String(state.scenario);
  D.lines.forEach((l,i)=>option($('focus'),i,`${l.id} (${D.nodes[l.from].zone}–${D.nodes[l.to].zone})`));
  $('focus').value=String(state.focus);
  async function readBlock(id){
    if(blockCache.has(id)){const value=blockCache.get(id);blockCache.delete(id);blockCache.set(id,value);return value;}
    if(typeof DecompressionStream==='undefined')throw new Error('This browser lacks gzip decompression. Open the HTML in a current Chrome, Edge, Firefox or Safari.');
    const text=$(id).textContent.trim(),raw=atob(text),bytes=Uint8Array.from(raw,c=>c.charCodeAt(0));
    const stream=new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
    const buffer=await new Response(stream).arrayBuffer(),headerLength=new DataView(buffer).getUint32(0,true);
    const header=JSON.parse(new TextDecoder().decode(new Uint8Array(buffer,4,headerLength)));
    const start=Math.ceil((4+headerLength)/8)*8,values=new DataView(buffer,start);
    const unpack=(spec,count)=>spec?Array.from({length:spec[1]},(_,i)=>values.getFloat64((spec[0]+i)*8,true)):new Array(count).fill(0);
    const frames=header.frames.map(f=>({...f,
      ...Object.fromEntries(['injD','injM'].map(k=>[k,unpack(f[k],D.nodes.length)])),
      ...Object.fromEntries(['flowD','flowM'].map(k=>[k,unpack(f[k],D.lines.length)]))}));
    blockCache.set(id,frames);
    while(blockCache.size>Math.max(8,seriesMeta.length*2))blockCache.delete(blockCache.keys().next().value);
    return frames;
  }
  function expandFrame(frame,meta){
    const scenario=scenarioMeta[meta.scenarioIndex],error=subtract(frame.injM,frame.injD);
    const deltaNP=scenario.zones.map(()=>0);
    error.forEach((v,n)=>deltaNP[scenario.zoneIndex[n]]+=v);
    const maxNP=Math.max(...deltaNP.map(Math.abs));
    return {...frame,id:scenario.id,label:scenario.label,scenarioIndex:meta.scenarioIndex,
      marketIndex:meta.marketIndex,market:D.marketStates[meta.marketIndex].id,
      zones:scenario.zones,ptdf:scenario.ptdf,error,deltaNP,maxNP,
      flowDifference:subtract(frame.flowM,frame.flowD)};
  }
  function updateAvailability(){
    let changed=false;
    if(!selected()){
      const next=framesAtTime.find(s=>s.scenarioIndex===state.scenario)||framesAtTime.find(s=>s.marketIndex===state.market)||framesAtTime[0];
      state.scenario=next.scenarioIndex;state.market=next.marketIndex;changed=true;
    }
    [...$('scenario').options].forEach((o,i)=>{o.disabled=!framesAtTime.some(s=>s.scenarioIndex===i);o.textContent=scenarioMeta[i].label+(o.disabled?' (unavailable)':'');});
    [...$('market-state').options].forEach((o,i)=>{o.disabled=!framesAtTime.some(s=>s.scenarioIndex===state.scenario&&s.marketIndex===i);o.textContent=D.marketStates[i].label+(o.disabled?' (unavailable)':'');});
    $('scenario').value=String(state.scenario);$('market-state').value=String(state.market);
    $('load-status').textContent='Market and shifted reference evaluated at the same hour.'+(changed?' Selected an available result.':'');
  }
  async function loadTime(t){
    const version=++loadVersion;loading=true;$('export-view').disabled=true;svg.style.opacity='.35';
    $('load-status').textContent=`Loading model timestep ${fmt(t,0)}…`;
    try{
      await fontsReady;
      const frames=await Promise.all(seriesMeta.map(async(meta,i)=>{
        const loc=timeLookup[i].get(t);if(!loc)return [];
        const frame=(await readBlock(loc.id))[loc.index];
        return expandFrame(frame,meta);
      }));
      if(version!==loadVersion)return;
      framesAtTime=frames.flat();state.time=t;
      updateAvailability();$('timestep').value=String(t);
      $('previous-time').disabled=t===D.times[0];$('next-time').disabled=t===D.times.at(-1);
      loading=false;svg.style.opacity='1';$('export-view').disabled=false;render();
    }catch(error){if(version!==loadVersion)return;$('load-status').textContent=`Cannot load timestep: ${error.message}`;svg.dataset.error=error.message;}
  }

  E('rect',{width:1120,height:920,fill:'white'});
  const defs=E('defs');
  E('rect',{x:P.x,y:P.y,width:P.w,height:P.h},E('clipPath',{id:'map-clip'},defs));
  const gradient=E('linearGradient',{id:'line-gradient'},defs);
  E('stop',{offset:'0%','stop-color':'#2366a6'},gradient);
  E('stop',{offset:'50%','stop-color':'#edf1f5'},gradient);
  E('stop',{offset:'100%','stop-color':'#ce581f'},gradient);
  T(58,38,'Nodal injection and line-flow differences',25,{'font-weight':'bold'});
  const subtitle=T(58,65,'',15,fillAttrs('#47596e'));
  const focusCaption=T(58,88,'',13,fillAttrs('#47596e'));
  function fillAttrs(fill){return {fill};}
  E('rect',{x:P.x,y:P.y,width:P.w,height:P.h,fill:'#f1f5f8',stroke:'#bfc9d5','stroke-width':1});
  const clipped=E('g',{'clip-path':'url(#map-clip)'});
  const landGroup=E('g',{},clipped),gridGroup=E('g',{},clipped),dcGroup=E('g',{},clipped),lineGroup=E('g',{},clipped),nodeGroup=E('g',{},clipped),labelGroup=E('g',{},clipped);
  const edgeTicks=E('g');
  const landPaths=countries.map(c=>E('path',{fill:'#fcfcfa',stroke:'#b6c0c9','stroke-width':.8,'fill-rule':'evenodd','pointer-events':'none'},landGroup));
  const dcPaths=D.dcLines.map((l,i)=>{
    const el=E('path',{fill:'none',stroke:'#7e8c9b','stroke-width':2.4,'stroke-dasharray':'6 4','data-dc-line':l.id,'pointer-events':'stroke'},dcGroup);
    el.addEventListener('pointermove',ev=>{if(loading||drag)return;showTooltip(ev,[`${l.id}: ${D.nodes[l.from].id} → ${D.nodes[l.to].id}`,'DC topology only; this decomposition concerns AC injections and AC line flows.']);});
    el.addEventListener('pointerleave',hideTooltip);return el;
  });

  const parallels=new Map();
  D.lines.forEach((l,i)=>{const key=[l.from,l.to].sort((a,b)=>a-b).join('-');if(!parallels.has(key))parallels.set(key,[]);parallels.get(key).push(i);});
  const offsets=new Array(D.lines.length).fill(0);
  parallels.forEach(ids=>ids.forEach((idx,j)=>offsets[idx]=(j-(ids.length-1)/2)*11));
  const lineGeometries=new Array(D.lines.length);
  const halos=[],linePaths=[],hits=[],lineLabels=[];
  D.lines.forEach((l,i)=>{
    halos.push(E('path',{fill:'none',stroke:'#24364b','stroke-width':7,opacity:0,'pointer-events':'none'},lineGroup));
    linePaths.push(E('path',{fill:'none','stroke-width':2.8,'stroke-linecap':'round','data-line':l.id,'pointer-events':'none'},lineGroup));
    const hit=E('path',{fill:'none',stroke:'transparent','stroke-width':12,'data-hit-line':l.id,cursor:'pointer',tabindex:0,role:'button','aria-label':`Inspect ${l.id}`},lineGroup);
    hit.addEventListener('pointermove',ev=>showLineTooltip(ev,i));
    hit.addEventListener('pointerleave',hideTooltip);
    hit.addEventListener('click',()=>{if(!dragged)chooseLine(i);});
    hit.addEventListener('keydown',ev=>{if(ev.key==='Enter'||ev.key===' '){ev.preventDefault();chooseLine(i);}});
    hits.push(hit);
    lineLabels.push(T(0,0,l.id,12,{'font-weight':'bold','paint-order':'stroke',stroke:'white','stroke-width':3,'stroke-linejoin':'round','pointer-events':'none'},labelGroup));
  });
  const nodeCircles=[],nodeLabels=[];
  D.nodes.forEach((n,i)=>{
    const circle=E('circle',{r:3,stroke:'white','stroke-width':1.2,tabindex:0,role:'img','data-node':n.id},nodeGroup);
    circle.addEventListener('pointermove',ev=>showNodeTooltip(ev,i));circle.addEventListener('pointerleave',hideTooltip);
    nodeCircles.push(circle);
    nodeLabels.push(T(0,0,n.id,10.5,{'paint-order':'stroke',stroke:'white','stroke-width':3,'pointer-events':'none'},labelGroup));
  });
  const mapDecor=E('g',{'pointer-events':'none'});
  const north=E('g',{},mapDecor);
  E('path',{d:`M${P.x+P.w-30},${P.y+48}l-6,16l6,-4l6,4Z`,fill:'#35475d'},north);
  T(P.x+P.w-30,P.y+41,'N',12,{'text-anchor':'middle'},north);
  const scaleBar=E('g',{},mapDecor);
  T(P.x+P.w/2,787,'Longitude',13,{'text-anchor':'middle'});
  T(18,P.y+P.h/2,'Latitude',13,{transform:`rotate(-90 18 ${P.y+P.h/2})`,'text-anchor':'middle'});
  const lineLegend=T(555,812,'Line-flow difference (MW)',14,{'font-weight':'bold'});
  const colourBar=E('rect',{x:555,y:827,width:410,height:13,fill:'url(#line-gradient)',stroke:'#c4cdd7','stroke-width':.5});
  const loTick=T(555,859,'',12),zeroTick=T(760,859,'0',12,{'text-anchor':'middle'}),hiTick=T(965,859,'',12,{'text-anchor':'end'});
  const scaleNote=T(555,884,'',11,fillAttrs('#687587'));
  const nodeLegend=E('g');
  const tooltip=$('tooltip');
  let lastValues=null,drag=null,dragged=false,frame=0;
  function showTooltip(ev,lines){tooltip.textContent=lines.join('\n');tooltip.style.display='block';const x=Math.min(ev.clientX+15,innerWidth-330);tooltip.style.left=`${Math.max(8,x)}px`;tooltip.style.top=`${Math.max(8,Math.min(ev.clientY+14,innerHeight-tooltip.offsetHeight-10))}px`;}
  function hideTooltip(){tooltip.style.display='none';}
  function showLineTooltip(ev,i){
    if(drag||loading)return;const l=D.lines[i],s=selected();
    showTooltip(ev,[l.id+': '+D.nodes[l.from].id+' → '+D.nodes[l.to].id,
      effectLabel(s)+': '+signed(s.flowDifference[i])+' MW',
      'Reference flow F(D): '+signed(s.flowD[i])+' MW',
      'Market flow F(M): '+signed(s.flowM[i])+' MW',
      'Sum of nodal contributions: '+signed(sum(nodeContribution(s,i)))+' MW']);
  }
  function showNodeTooltip(ev,i){
    if(drag||loading)return;const s=selected();
    showTooltip(ev,[D.nodes[i].id+' ('+D.nodes[i].zone+')',
      'INJ(D): '+signed(s.injD[i])+' MW',
      'INJ(M), '+s.market+': '+signed(s.injM[i])+' MW',
      'Market − reference: '+signed(s.error[i])+' MW',
      D.lines[state.focus].id+' sensitivity −H: '+(-s.ptdf[state.focus][i]).toFixed(6)+' MW/MW',
      'Contribution: '+signed(nodeContribution(s)[i])+' MW']);
  }
  function chooseLine(i){state.focus=i;$('focus').value=String(i);hideTooltip();render();}
  function quadratic(l,i){const a=point(positions[l.from]),b=point(positions[l.to]),dx=b[0]-a[0],dy=b[1]-a[1],len=Math.hypot(dx,dy)||1;
    const canonical=l.from<l.to?1:-1,off=offsets[i]*canonical;
    const c=[(a[0]+b[0])/2-dy/len*off,(a[1]+b[1])/2+dx/len*off];
    return {d:`M${a}Q${c} ${b}`,mid:[.25*a[0]+.5*c[0]+.25*b[0],.25*a[1]+.5*c[1]+.25*b[1]]};}
  function grid(){
    gridGroup.replaceChildren();edgeTicks.replaceChildren();
    const [left,bottom]=inv(view.cx-view.w/2,view.cy-view.h/2),[right,top]=inv(view.cx+view.w/2,view.cy+view.h/2);
    const step=(right-left)>20?5:(right-left)>9?2:(right-left)>4?1:.5;
    for(let lon=Math.ceil(left/step)*step;lon<right;lon+=step){const x=point(merc(lon,0))[0];E('line',{x1:x,x2:x,y1:P.y,y2:P.y+P.h,stroke:'#d6dfe7','stroke-width':.65,'stroke-dasharray':'3 5','pointer-events':'none'},gridGroup);T(x,P.y+P.h+22,`${Math.abs(lon)}°${lon<0?'W':'E'}`,11,{'text-anchor':'middle'},edgeTicks);}
    const latstep=(top-bottom)>12?5:(top-bottom)>6?2:(top-bottom)>3?1:.5;
    for(let lat=Math.ceil(bottom/latstep)*latstep;lat<top;lat+=latstep){const y=point(merc(0,lat))[1];E('line',{x1:P.x,x2:P.x+P.w,y1:y,y2:y,stroke:'#d6dfe7','stroke-width':.65,'stroke-dasharray':'3 5','pointer-events':'none'},gridGroup);T(P.x-8,y+4,`${Math.abs(lat)}°${lat<0?'S':'N'}`,11,{'text-anchor':'end'},edgeTicks);}
    scaleBar.replaceChildren();
    const barY=P.y+P.h-25,barX=P.x+22,latitude=inv(view.cx,view.cy-view.h/2+.04*view.h)[1];
    const available=view.w/P.w*145*Math.cos(latitude*Math.PI/180)/1000;
    const km=[1,2,5,10,20,50,100,200,500,1000,2000].filter(k=>k<=available).pop()||1;
    const width=km*1000/Math.cos(latitude*Math.PI/180)/view.w*P.w;
    E('rect',{x:barX-7,y:barY-24,width:width+32,height:37,fill:'white',opacity:.9},scaleBar);
    E('path',{d:`M${barX},${barY-5}v5h${width}v-5`,fill:'none',stroke:'#405269','stroke-width':1.5},scaleBar);
    T(barX+width/2,barY-9,`${km} km`,10,{'text-anchor':'middle'},scaleBar);
  }
  function render(){
    if(loading||!selected())return;
    const s=selected(),v=dataValues();lastValues=v;nodeScale=densityScale();strokeScale=nodeScale*state.lineWidth;
    const longSubtitle=s.label+' · '+s.market+' − shifted reference · delivery hour '+fmt(state.time,0);
    subtitle.textContent=longSubtitle;subtitle.setAttribute('font-size','15');
    const titleWidth=subtitle.getComputedTextLength();if(titleWidth>1004)subtitle.setAttribute('font-size',Math.max(8,15*1004/titleWidth));
    $('page-context').textContent=`Model hour ${fmt(state.time,0)} · ${D.nodes.length} nodes · ${D.lines.length} AC lines`;
    focusCaption.textContent=effectLabel(s)+' · '+D.lines[state.focus].id+': '+signed(v.lines[state.focus])+' MW';
    $('comparison-description').textContent='ΔINJ = '+s.market+' − shifted reference, from this scenario.';
    landPaths.forEach((el,i)=>el.setAttribute('d',countries[i].polygons.map(poly=>poly.map(pathRing).join('')).join('')));
    grid();
    dcPaths.forEach((el,i)=>{const l=D.dcLines[i];el.setAttribute('d',`M${point(positions[l.from])}L${point(positions[l.to])}`);el.setAttribute('stroke-width',2.4*strokeScale);el.setAttribute('display',state.dc?'inline':'none');el.setAttribute('stroke','#7e8c9b');});
    D.lines.forEach((l,i)=>{
      const geom=quadratic(l,i);lineGeometries[i]=geom;
      [linePaths[i],hits[i],halos[i]].forEach(el=>{el.setAttribute('d',geom.d);el.setAttribute('display',visibleLine(i)?'inline':'none');});
      linePaths[i].setAttribute('stroke',diverge(v.lines[i],v.lineLimit));
      linePaths[i].setAttribute('stroke-width',(i===state.focus?4.2:2.6)*strokeScale);hits[i].setAttribute('stroke-width',Math.max(6,12*Math.min(1,strokeScale)));
      linePaths[i].setAttribute('data-value',v.lines[i]);
      halos[i].setAttribute('opacity',i===state.focus?.75:0);halos[i].setAttribute('stroke-width',4.2*strokeScale+2.8);
      const show=visibleLine(i)&&(state.lineLabels||i===state.focus);
      lineLabels[i].setAttribute('display',show?'inline':'none');lineLabels[i].setAttribute('x',geom.mid[0]+5);lineLabels[i].setAttribute('y',geom.mid[1]-5);
    });
    D.nodes.forEach((n,i)=>{
      const [x,y]=point(positions[i]),val=cleanZero(v.nodes[i]),ratio=Math.min(1,Math.abs(val)/v.nodeLimit);
      nodeCircles[i].setAttribute('cx',x);nodeCircles[i].setAttribute('cy',y);nodeCircles[i].setAttribute('r',Math.max(1.2,Math.sqrt(7+ratio*(22**2-7))*nodeScale));nodeCircles[i].setAttribute('stroke-width',1.2*nodeScale);
      const fill=state.nodeMode==='attribution'?diverge(val,v.nodeLimit):val>0?'#20846b':val<0?'#b64b5c':'#9da8b5';
      nodeCircles[i].setAttribute('fill',fill);nodeCircles[i].setAttribute('fill-opacity',.9);nodeCircles[i].setAttribute('data-value',v.nodes[i]);
      nodeCircles[i].setAttribute('aria-label',`${n.id}: ${signed(v.nodes[i])} MW`);
      nodeLabels[i].setAttribute('x',x+7);nodeLabels[i].setAttribute('y',y-8);nodeLabels[i].setAttribute('display',state.nodeLabels?'inline':'none');
    });
    placeNodeLabels();
    colourBar.setAttribute('fill',v.lineZero?'#d4dbe2':'url(#line-gradient)');
    loTick.textContent=v.lineZero?'':`−${fmt(v.lineLimit,v.lineLimit<1?2:0)}`;hiTick.textContent=v.lineZero?'':`+${fmt(v.lineLimit,v.lineLimit<1?2:0)}`;
    zeroTick.textContent=v.lineZero?'All visible differences < 10⁻⁶ MW in magnitude':'0';
    scaleNote.textContent=state.scale==='common'?'Common across scenarios and market states at this timestep':'Scale fitted to selected result';
    nodeLegend.replaceChildren();
    const attr=state.nodeMode==='attribution';
    const nodeTitle=T(58,812,attr?`Contribution to ${D.lines[state.focus].id} difference (MW)`:'Nodal injection difference ΔINJ (MW)',14,{'font-weight':'bold'},nodeLegend);
    const nodeTitleWidth=nodeTitle.getComputedTextLength();if(nodeTitleWidth>475)nodeTitle.setAttribute('font-size',14*475/nodeTitleWidth);
    for(const [x,text,color] of [[68,attr?'Negative contribution':'Less injection (−)',attr?'#2366a6':'#b64b5c'],[280,attr?'Positive contribution':'More injection (+)',attr?'#ce581f':'#20846b']]){
      E('circle',{cx:x,cy:837,r:6,fill:color},nodeLegend);T(x+13,841,text,11,{},nodeLegend);
    }
    if(v.nodeZero)T(58,884,'All node values < 10⁻⁶ MW in magnitude',11,fillAttrs('#687587'),nodeLegend);
    else [0.1,.5,1].forEach((fraction,j)=>{const x=80+j*138,r=Math.max(1.2,Math.sqrt(7+fraction*(22**2-7))*nodeScale);E('circle',{cx:x,cy:882,r,fill:'none',stroke:'#66768b','stroke-width':1.1},nodeLegend);T(x+27,886,fmt(v.nodeLimit*fraction,v.nodeLimit*fraction<1?2:0),11,{},nodeLegend);});
    updateDetails();
    svg.dataset.scenario=s.id;svg.dataset.focus=D.lines[state.focus].id;
    svg.dataset.marketState=s.market;
    svg.dataset.maxZonalDifference=s.maxNP;
    svg.dataset.time=state.time;
    svg.dataset.comparison=D.comparison;
    svg.dataset.lineLimit=v.lineLimit;svg.dataset.nodeLimit=v.nodeLimit;
  }
  function placeNodeLabels(){
    if(!state.nodeLabels)return;
    const occupied=lineLabels.filter(el=>el.getAttribute('display')!=='none').map(el=>{const b=el.getBBox();return {x:b.x-2,y:b.y-2,w:b.width+4,h:b.height+4};});
    const circles=nodeCircles.map(el=>({x:Number(el.getAttribute('cx')),y:Number(el.getAttribute('cy')),r:Number(el.getAttribute('r'))}));
    const overlap=(a,b)=>Math.max(0,Math.min(a.x+a.w,b.x+b.w)-Math.max(a.x,b.x))*Math.max(0,Math.min(a.y+a.h,b.y+b.h)-Math.max(a.y,b.y));
    [...D.nodes.keys()].sort((a,b)=>circles[b].r-circles[a].r).forEach(i=>{
      const el=nodeLabels[i],{x,y,r}=circles[i],w=el.getComputedTextLength()+4,h=14,gap=r+4;
      if(x<P.x||x>P.x+P.w||y<P.y||y>P.y+P.h){el.setAttribute('display','none');return;}
      const choices=[[x+gap,y-h-2],[x+gap,y+2],[x-gap-w,y-h-2],[x-gap-w,y+2],[x-w/2,y-gap-h],[x-w/2,y+gap],[x+gap,y-h/2],[x-gap-w,y-h/2]];
      let best=null;
      choices.forEach(([tx,ty],rank)=>{
        const b={x:tx,y:ty,w,h};
        if(tx<P.x+3||tx+w>P.x+P.w-3||ty<P.y+3||ty+h>P.y+P.h-3)return;
        const score=rank+occupied.reduce((s,o)=>s+overlap(b,o)*100,0)+circles.reduce((s,o,j)=>j===i?s:s+overlap(b,{x:o.x-o.r,y:o.y-o.r,w:2*o.r,h:2*o.r})*10,0);
        if(!best||score<best.score)best={...b,score};
      });
      if(best){el.setAttribute('x',best.x+2);el.setAttribute('y',best.y+11);occupied.push(best);}else el.setAttribute('display','none');
    });
  }
  function updateDetails(){
    const s=selected(),l=D.lines[state.focus],i=state.focus;
    $('selected-title').textContent=`Inspected line ${l.id}`;
    const total=sum(nodeContribution(s));
    const values=[['From',D.nodes[l.from].id],['To',D.nodes[l.to].id],['Selected flow effect',`${signed(s.flowDifference[i])} MW`],['Sum of contributions',`${signed(total)} MW`],['Reconstruction error',`${(s.flowDifference[i]-total).toExponential(2)} MW`]];
    $('selected-values').replaceChildren();values.forEach(([k,v])=>addRow($('selected-values'),k,v));
    const comparison=[['Shifted reference F(D)',s.flowD[i]],['Selected market F(M)',s.flowM[i]],['Difference F(M) − F(D)',s.flowDifference[i]]];
    $('decomposition-values').replaceChildren();comparison.forEach(([k,v])=>addRow($('decomposition-values'),k,signed(v)));
    $('error-title').textContent='Injection difference at this hour';
    $('error-values').replaceChildren();
    addRow($('error-values'),'Sum of absolute values',fmt(sum(s.error.map(Math.abs)))+' MW');
    addRow($('error-values'),'RMS over nodes',fmt(rms(s.error))+' MW');
    addRow($('error-values'),'Largest zonal NP gap',s.maxNP.toExponential(2)+' MW');
    $('zonal-values').replaceChildren();
    s.zones.forEach((z,j)=>addRow($('zonal-values'),z,signed(s.deltaNP[j])+' MW'));
    const contributions=nodeContribution(s).map((v,j)=>({v,j})).sort((a,b)=>Math.abs(b.v)-Math.abs(a.v));
    $('top-description').textContent='Contribution to '+l.id+' market-reference flow difference, signed MW';
    $('top-nodes').replaceChildren();contributions.slice(0,5).forEach(r=>addRow($('top-nodes'),D.nodes[r.j].id,signed(r.v)));
  }
  function addRow(body,key,value){const row=document.createElement('tr'),a=document.createElement('td'),b=document.createElement('td');a.textContent=key;b.textContent=value;row.append(a,b);body.append(row);}
  function queueRender(){if(!frame)frame=requestAnimationFrame(()=>{frame=0;render();});}
  function svgPoint(ev){const rect=svg.getBoundingClientRect();return [(ev.clientX-rect.left)/rect.width*1120,(ev.clientY-rect.top)/rect.height*920];}
  function inPlot(p){return p[0]>=P.x&&p[0]<=P.x+P.w&&p[1]>=P.y&&p[1]<=P.y+P.h;}
  function zoom(factor,at=[P.x+P.w/2,P.y+P.h/2]){
    const nextW=Math.max(initial.w/30,Math.min(initial.w*2.5,view.w*factor));factor=nextW/view.w;
    const mx=view.cx+(at[0]-P.x-P.w/2)/P.w*view.w,my=view.cy-(at[1]-P.y-P.h/2)/P.h*view.h;
    view.cx=mx+(view.cx-mx)*factor;view.cy=my+(view.cy-my)*factor;view.w*=factor;view.h*=factor;hideTooltip();render();
  }
  svg.addEventListener('wheel',ev=>{const p=svgPoint(ev);if(inPlot(p)){ev.preventDefault();zoom(Math.exp(Math.sign(ev.deltaY)*.14),p);}},{passive:false});
  svg.addEventListener('pointerdown',ev=>{const p=svgPoint(ev);if(ev.button!==0||!inPlot(p))return;drag={x:ev.clientX,y:ev.clientY,cx:view.cx,cy:view.cy,pointer:ev.pointerId};dragged=false;});
  svg.addEventListener('pointermove',ev=>{if(!drag)return;const rect=svg.getBoundingClientRect(),dx=(ev.clientX-drag.x)/rect.width*1120,dy=(ev.clientY-drag.y)/rect.height*920;if(!dragged&&Math.abs(dx)+Math.abs(dy)>4){dragged=true;svg.setPointerCapture(drag.pointer);}if(!dragged)return;view.cx=drag.cx-dx/P.w*view.w;view.cy=drag.cy+dy/P.h*view.h;hideTooltip();queueRender();});
  const stopDrag=()=>{if(drag){drag=null;setTimeout(()=>{dragged=false;},0);}};
  svg.addEventListener('pointerup',stopDrag);svg.addEventListener('pointercancel',stopDrag);
  svg.addEventListener('dblclick',ev=>{const p=svgPoint(ev);if(inPlot(p))zoom(.65,p);});
  $('zoom-in').onclick=()=>zoom(.8);$('zoom-out').onclick=()=>zoom(1.25);$('reset-view').onclick=()=>{Object.assign(view,initial);render();};
  [['scenario','scenario',Number],['market-state','market',Number],['focus','focus',Number],['node-mode','nodeMode',String],['line-scope','scope',String],['scale-mode','scale',String]].forEach(([id,key,cast])=>$(id).addEventListener('change',()=>{state[key]=cast($(id).value);if(key==='market'||key==='scenario'){if(loading)return;updateAvailability();}hideTooltip();render();}));
  [['node-labels','nodeLabels'],['line-labels','lineLabels'],['show-dc','dc']].forEach(([id,key])=>$(id).addEventListener('change',()=>{state[key]=$(id).checked;render();}));
  let widthTimer=0;$('line-width').addEventListener('input',()=>{state.lineWidth=Number($('line-width').value)/100;$('line-width-value').textContent=`${$('line-width').value}%`;clearTimeout(widthTimer);widthTimer=setTimeout(()=>{hideTooltip();render();},40);});
  // The builder's line_width keyword sets the slider's starting value (default 100 %).
  $('line-width').value=String(Math.round(100*state.lineWidth));$('line-width-value').textContent=`${Math.round(100*state.lineWidth)}%`;
  function exportSvg(){
    const clone=svg.cloneNode(true);clone.setAttribute('xmlns',NS);clone.setAttribute('width','1120');clone.setAttribute('height','920');
    clone.style.opacity='1';
    const fontStyle=document.createElementNS(NS,'style');fontStyle.textContent=`@font-face{font-family:NetworkMapFont;src:url(data:font/ttf;base64,${fontData.regular})} @font-face{font-family:NetworkMapFont;font-weight:bold;src:url(data:font/ttf;base64,${fontData.bold})}`;clone.querySelector('defs').appendChild(fontStyle);
    clone.querySelectorAll('[data-hit-line]').forEach(el=>el.remove());
    clone.querySelectorAll('[tabindex]').forEach(el=>el.removeAttribute('tabindex'));
    const metadata=document.createElementNS(NS,'metadata');
    metadata.textContent=JSON.stringify({time:state.time,scenario:selected().id,marketState:selected().market,
      comparison:D.comparison,maxZonalNPGapMW:selected().maxNP,
      flowProjection:'-PTDF times generation-positive market-reference difference',
      focus:D.lines[state.focus].id,nodeMode:state.nodeMode,lineScope:state.scope,scaleMode:state.scale,
      nodeLabels:state.nodeLabels,lineLabels:state.lineLabels,dcTopology:state.dc,viewport:{...view},
      lineColourLimit:lastValues.lineLimit,nodeMagnitudeLimit:lastValues.nodeLimit});
    clone.insertBefore(metadata,clone.firstChild);
    return '<?xml version="1.0" encoding="UTF-8"?>\n'+new XMLSerializer().serializeToString(clone);
  }
  function download(blob,name){const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download=name;document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),2000);}
  $('export-view').addEventListener('click',async()=>{
    const button=$('export-view'),format=$('export-format').value;
    if(loading)return;
    const name=('pattern_error_t'+state.time+'_'+selected().id+'_market-'+selected().market+'_'+D.lines[state.focus].id+'_'+state.nodeMode).replace(/[<>:"/\\\\|?*]/g,'_');
    button.disabled=true;$('status').textContent='Preparing the current view…';
    try{
      const source=exportSvg();
      if(format==='svg')download(new Blob([source],{type:'image/svg+xml;charset=utf-8'}),name+'.svg');
      else if(format==='pdf'){
        const doc=new window.jspdf.jsPDF({orientation:'landscape',unit:'pt',format:[840,690],compress:true});
        doc.addFileToVFS('NetworkMap-Regular.ttf',fontData.regular);doc.addFont('NetworkMap-Regular.ttf','NetworkMapFont','normal');
        doc.addFileToVFS('NetworkMap-Bold.ttf',fontData.bold);doc.addFont('NetworkMap-Bold.ttf','NetworkMapFont','bold');
        const element=new DOMParser().parseFromString(source,'image/svg+xml').documentElement;
        // svg2pdf paints text strokes after fills. Explicitly draw the white
        // outline first so the PDF preserves SVG paint-order="stroke" labels.
        element.querySelectorAll('text[paint-order="stroke"]').forEach(text=>{
          const outline=text.cloneNode(true);outline.setAttribute('fill','none');outline.removeAttribute('paint-order');
          text.parentNode.insertBefore(outline,text);text.removeAttribute('stroke');text.removeAttribute('stroke-width');text.removeAttribute('paint-order');
        });
        const holder=document.createElement('div');holder.style.cssText='position:fixed;left:-10000px;top:0;width:1120px';holder.appendChild(element);document.body.appendChild(holder);
        try{
          await doc.svg(element,{x:0,y:0,width:840,height:690});
          doc.setProperties({title:'Nodal injection and line-flow differences',subject:element.querySelector('metadata').textContent});
          download(doc.output('blob'),name+'.pdf');
        }finally{holder.remove();}
      }else {
        const blob=new Blob([source],{type:'image/svg+xml;charset=utf-8'}),url=URL.createObjectURL(blob),img=new Image();
        try{await new Promise((resolve,reject)=>{img.onload=resolve;img.onerror=()=>reject(new Error('PNG rendering failed.'));img.src=url;});
          const canvas=document.createElement('canvas');canvas.width=3360;canvas.height=2760;const ctx=canvas.getContext('2d');ctx.fillStyle='white';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(img,0,0,canvas.width,canvas.height);
          const png=await new Promise(resolve=>canvas.toBlob(resolve,'image/png'));if(!png)throw new Error('PNG export is unavailable.');download(png,name+'.png');
        }finally{URL.revokeObjectURL(url);}
      }
      $('status').textContent=`${format.toUpperCase()} exported with the current view.`;
    }catch(err){$('status').textContent=err.message;}finally{button.disabled=false;}
  });
  $('timestep').addEventListener('change',()=>loadTime(Number($('timestep').value)));
  $('previous-time').onclick=()=>loadTime(D.times[Math.max(0,D.times.indexOf(Number($('timestep').value))-1)]);
  $('next-time').onclick=()=>loadTime(D.times[Math.min(D.times.length-1,D.times.indexOf(Number($('timestep').value))+1)]);
  loadTime(state.time);
})();
