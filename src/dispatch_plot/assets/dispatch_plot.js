/* Offline dispatch viewer. No requests or external resources. */
(() => {
  'use strict';
  const $=id=>document.getElementById(id),D=JSON.parse($('plot-data').textContent),NS='http://www.w3.org/2000/svg',svg=$('figure');
  // The catalog's year selector owns navigation for single-scenario frames.
  if(D.scenarios.length===1&&window.self!==window.top)$('scenario').closest('label').hidden=true;
  const fontData=JSON.parse($('map-fonts').textContent);
  const fontsReady=Promise.all([['regular','normal'],['bold','bold']].map(async([key,weight])=>{
    const f=new FontFace('PlotFont',`url(data:font/ttf;base64,${fontData[key]})`,{weight});document.fonts.add(await f.load());
  }));
  const E=(tag,attrs={},parent=svg,text=null)=>{const el=document.createElementNS(NS,tag);for(const [k,v] of Object.entries(attrs))el.setAttribute(k,v);if(text!==null)el.textContent=text;if(parent)parent.appendChild(el);return el;};
  const T=(x,y,text,size=13,attrs={},parent=svg)=>E('text',{x,y,'font-family':'PlotFont','font-size':size,fill:'#27374b',...attrs},parent,text);
  // Rounds -0.004 to 0.00 rather than −0.00.
  const fmt=(v,d=2)=>{const r=Number(Number(v).toFixed(d));return (r===0?0:r).toLocaleString('en-GB',{minimumFractionDigits:d,maximumFractionDigits:d});};
  const W=1120,X0=84,X1=862,PW=X1-X0,LEGX=890,TOP=132,GAP=48,MAXBINS=1200,INK='#1c2b40',TOL=1e-6;
  // Series colours pass the browser's own colour parser (hex output keeps PDF export exact);
  // a colour it rejects falls back to the WIP template colour chosen by the builder.
  const parser=document.createElement('canvas').getContext('2d');
  const parseColor=c=>{if(typeof c!=='string'||!c.trim())return null;parser.fillStyle='#010203';parser.fillStyle=c.trim();const r=parser.fillStyle;return r==='#010203'&&c.trim().toLowerCase()!=='#010203'?null:r;};
  const COLORS=D.series.map(s=>parseColor(s.color)??parseColor(s.fallback)??'#87969e');
  const state={scenario:D.initialScenario,zone:D.initialZone,unit:D.initialUnit,show:{Redispatch:true,DayAhead:true,price:true,load:true,cap:true},shared:true};
  const cache=new Map();let packet=null,view=null,frame=null,loading=true,version=0,brush=null;
  const meta=()=>D.scenarios[state.scenario];
  const factor=()=>state.unit==='GW'?1e-3:1;
  const lowerBound=(a,v)=>{let lo=0,hi=a.length;while(lo<hi){const m=(lo+hi)>>1;if(a[m]<v)lo=m+1;else hi=m;}return lo;};
  function option(sel,value,label){const o=document.createElement('option');o.value=value;o.textContent=label;sel.appendChild(o);}
  D.scenarios.forEach((s,i)=>option($('scenario'),i,s.label));$('scenario').value=state.scenario;$('unit').value=state.unit;
  for(const id of ['range-start','range-end']){$(id).min=D.times[0];$(id).max=D.times.at(-1);}
  async function readScenario(index){
    if(cache.has(index))return cache.get(index);
    const m=D.scenarios[index],raw=atob($(m.block).textContent.trim()),bytes=Uint8Array.from(raw,c=>c.charCodeAt(0));
    const buffer=await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
    const expected=m.stages.reduce((n,s)=>n+s.columns.length*s.times.length,0)+m.zones.length*m.times.length+(m.price?m.zones.length*m.price.times.length:0);
    if(buffer.byteLength!==expected*8)throw new Error('Embedded data size mismatch');
    const p=new Float64Array(buffer);cache.set(index,p);while(cache.size>3)cache.delete(cache.keys().next().value);return p;
  }
  function syncScenario(){
    const m=meta(),sel=$('zone');sel.replaceChildren();m.zones.forEach(z=>option(sel,z,z));
    if(!m.zones.includes(state.zone))state.zone=m.zones[0];sel.value=state.zone;
    for(const id of ['Redispatch','DayAhead']){const has=m.stages.some(s=>s.id===id),box=$('show-'+id);box.disabled=!has;box.closest('label').title=has?'':'Not saved for this scenario';}
    $('show-price').disabled=!m.price;$('show-price').closest('label').title=m.price?'':'No zonal day-ahead prices saved for this scenario';
  }
  function setWindow(a,b){$('range-start').value=a;$('range-end').value=b;}
  function selection(){
    const ra=$('range-start').value,rb=$('range-end').value,a=Number(ra),b=Number(rb),t=meta().times;
    if(!String(ra).trim()||!String(rb).trim()||!Number.isSafeInteger(a)||!Number.isSafeInteger(b))throw new Error('Enter integer model timesteps.');
    if(a>b)throw new Error('The first timestep must be at or before the last.');
    const i=lowerBound(t,a);if(i>=t.length||t[i]>b)throw new Error(`No saved results in this window; saved timesteps of this scenario: ${t[0]}–${t.at(-1)}.`);
    return {a,b};
  }
  // Wide windows are drawn as means over equal bins of timesteps, at most MAXBINS bins.
  function compute(p,sel){
    const m=meta(),zi=m.zones.indexOf(state.zone),span=sel.b-sel.a+1,bw=Math.max(1,Math.ceil(span/MAXBINS)),n=Math.ceil(span/bw);
    const each=(times,f)=>{for(let i=lowerBound(times,sel.a);i<times.length&&times[i]<=sel.b;i++)f(i,Math.floor((times[i]-sel.a)/bw));};
    const binned=(times,offset)=>{const sum=new Float64Array(n),cnt=new Int32Array(n);each(times,(i,k)=>{const v=p[offset+i];if(!Number.isNaN(v)){sum[k]+=v;cnt[k]++;}});return Float64Array.from(sum,(s,k)=>cnt[k]?s/cnt[k]:NaN);};
    const total=(times,offset)=>{let s=0,c=0;each(times,i=>{const v=p[offset+i];if(!Number.isNaN(v)){s+=v;c++;}});return {sum:s,count:c};};
    const loadOffset=m.load.offset+zi*m.times.length;
    const stages=m.stages.map(s=>{
      const cols=s.columns.filter(c=>c[0]===zi).map(([,series,side,offset])=>({series,side,values:binned(s.times,offset),energy:total(s.times,offset).sum}));
      let count=0,loadEnergy=0,first=NaN,last=NaN;const present=new Uint8Array(n);
      each(s.times,(i,k)=>{if(!count)first=i;last=i;count++;present[k]=1;loadEnergy+=p[loadOffset+lowerBound(m.times,s.times[i])];});
      return {id:s.id,label:s.label,cols,count,present,loadEnergy,residual:s.residual[zi],window:count?s.times.slice(first,last+1):[]};
    });
    const priceOffset=m.price?m.price.offset+zi*m.price.times.length:0,priceTotal=m.price?total(m.price.times,priceOffset):null;
    return {sel,bw,n,zi,load:binned(m.times,loadOffset),stages,price:m.price?binned(m.price.times,priceOffset):null,priceMean:priceTotal&&priceTotal.count?priceTotal.sum/priceTotal.count:NaN};
  }
  async function updateData(){
    const token=++version;loading=true;$('export-view').disabled=true;hideTooltip();svg.style.opacity='.35';delete svg.dataset.ready;
    $('load-status').classList.remove('error');$('load-status').textContent='Reading saved results…';
    try{
      const sel=selection(),p=await readScenario(state.scenario);await fontsReady;if(token!==version)return;
      packet=p;view=compute(p,sel);
      const span=sel.b-sel.a+1,counts=view.stages.map(s=>`${s.label}: ${fmt(s.count,0)}`).join(', ');
      $('load-status').textContent=`Model timesteps ${sel.a}–${sel.b} (${fmt(span,0)} indices; saved ${counts}).`;
      loading=false;svg.style.opacity='1';$('export-view').disabled=false;render();
    }catch(e){if(token!==version)return;view=null;loading=false;svg.style.opacity='1';$('load-status').classList.add('error');$('load-status').textContent=e.message;svg.dataset.error=e.message;}
  }
  // Axis helpers. Bins are drawn as steps covering [first timestep, last timestep + 1).
  function niceTicks(lo,hi,count=5,integer=false){
    if(!(hi>lo)){const d=Math.abs(lo)||1;lo-=d/2;hi+=d/2;}
    const raw=(hi-lo)/count,mag=10**Math.floor(Math.log10(raw)),e=raw/mag;let step=(e>=7.5?10:e>=3.5?5:e>=1.5?2:1)*mag;if(integer)step=Math.max(1,Math.round(step));
    const lo2=Math.floor(lo/step+1e-9)*step,hi2=Math.ceil(hi/step-1e-9)*step,ticks=[];for(let v=lo2;v<=hi2+step*1e-9;v+=step)ticks.push(Math.abs(v)<step*1e-9?0:v);
    return {lo:lo2,hi:hi2,ticks,step};
  }
  const tickText=(v,step)=>fmt(v,step>=1?0:Math.min(3,Math.ceil(-Math.log10(step))));
  const X=t=>X0+(t-view.sel.a)/(view.sel.b+1-view.sel.a)*PW;
  const binStart=k=>view.sel.a+k*view.bw,binEnd=k=>Math.min(view.sel.b,view.sel.a+(k+1)*view.bw-1);
  const bx0=k=>X(binStart(k)),bx1=k=>X(binEnd(k)+1);
  function stepArea(lower,upper,Y){
    let d='';const n=lower.length;
    for(let k=0;k<n;){
      if(!Number.isFinite(upper[k])){k++;continue;}let e=k;while(e+1<n&&Number.isFinite(upper[e+1]))e++;
      let top='',bottom='';
      for(let i=k;i<=e;i++){const y=Y(upper[i]).toFixed(2);top+=`${i===k?'M':'L'}${bx0(i).toFixed(2)},${y}L${bx1(i).toFixed(2)},${y}`;}
      for(let i=e;i>=k;i--){const y=Y(lower[i]).toFixed(2);bottom+=`L${bx1(i).toFixed(2)},${y}L${bx0(i).toFixed(2)},${y}`;}
      d+=top+bottom+'Z';k=e+1;
    }
    return d;
  }
  function stepLine(values,Y){
    let d='',open=false;
    for(let k=0;k<values.length;k++){
      if(!Number.isFinite(values[k])){open=false;continue;}const y=Y(values[k]).toFixed(2);
      d+=`${open?'L':'M'}${bx0(k).toFixed(2)},${y}L${bx1(k).toFixed(2)},${y}`;open=true;
    }
    return d;
  }
  // Upward bands in series order (the curtailment cap is the last series), downward bands below zero.
  function stack(s){
    const n=view.n,up=new Float64Array(n),down=new Float64Array(n),bands=[];
    for(const c of [...s.cols].sort((x,y)=>x.series-y.series)){
      const cap=D.series[c.series].cap;if(cap&&!state.show.cap)continue;
      const lower=new Float64Array(n),upper=new Float64Array(n);let visible=false;
      for(let k=0;k<n;k++){const v=c.values[k];if(Number.isNaN(v)){lower[k]=upper[k]=NaN;continue;}
        if(c.side>0){lower[k]=up[k];up[k]+=v;upper[k]=up[k];}else{upper[k]=down[k];down[k]+=v;lower[k]=down[k];}
        if(Math.abs(v)>TOL)visible=true;}
      if(visible)bands.push({c,lower,upper,cap});
    }
    return {bands,up,down};
  }
  function extent(st){
    let lo=0,hi=0;const f=factor();
    for(let k=0;k<view.n;k++){hi=Math.max(hi,st.up[k]);lo=Math.min(lo,st.down[k]);if(state.show.load&&Number.isFinite(view.load[k])){hi=Math.max(hi,view.load[k]);lo=Math.min(lo,view.load[k]);}}
    return [lo*f,hi*f];
  }
  // Legend lists every series the zone has in a visible panel over the scenario, top of the stack first.
  function legendSeries(){
    const m=meta(),zi=m.zones.indexOf(state.zone),set=new Set();
    for(const s of m.stages)if(state.show[s.id])for(const c of s.columns)if(c[0]===zi&&(state.show.cap||!D.series[c[1]].cap))set.add(c[1]);
    return [...set].sort((a,b)=>b-a);
  }
  const tooltip=$('tooltip');
  function hideTooltip(){tooltip.style.display='none';}
  function showTooltip(ev,head,rows){
    tooltip.replaceChildren();const h=document.createElement('div');h.className='tip-head';h.textContent=head;tooltip.append(h);
    for(const r of rows){
      if(r==='sep'){const s=document.createElement('div');s.className='tip-sep';tooltip.append(s);continue;}
      const row=document.createElement('div'),sw=document.createElement('span'),label=document.createElement('span'),value=document.createElement('span');
      row.className='tip-row';sw.className='sw';if(r.color)sw.style.background=r.color;else sw.style.visibility='hidden';if(r.pale)sw.style.opacity='.45';
      label.textContent=r.label;value.textContent=r.value;row.append(sw,label,value);tooltip.append(row);
    }
    tooltip.style.display='block';
    tooltip.style.left=`${Math.max(8,Math.min(ev.clientX+16,innerWidth-tooltip.offsetWidth-10))}px`;
    tooltip.style.top=`${Math.max(8,Math.min(ev.clientY+16,innerHeight-tooltip.offsetHeight-10))}px`;
  }
  const binLabel=k=>{const a=binStart(k),b=binEnd(k);return a===b?`Model timestep ${a}`:`Model timesteps ${a}–${b} (mean)`;};
  function render(){
    if(!view||loading)return;delete svg.dataset.error;svg.replaceChildren();
    const m=meta(),f=factor(),unit=state.unit,panels=[];
    for(const s of view.stages)if(state.show[s.id])panels.push({kind:'stage',stage:s,st:stack(s),h:270});
    if(view.price&&state.show.price)panels.push({kind:'price',h:130});
    const legend=legendSeries(),legendRows=legend.length+(state.show.load&&panels.some(p=>p.kind==='stage')?1:0)+(panels.some(p=>p.kind==='price')?1:0);
    let y=TOP;for(const p of panels){p.top=y;y+=p.h+GAP;}
    const bottom=panels.length?panels.at(-1).top+panels.at(-1).h:TOP+200;
    const H=Math.max(bottom+92,TOP+40+legendRows*19);svg.setAttribute('viewBox',`0 0 ${W} ${H}`);frame={panels,H};
    E('rect',{width:W,height:H,fill:'white'});
    const defs=E('defs');
    T(X0-60,34,'Dispatch & day-ahead prices',22,{'font-weight':'bold'});
    const subtitle=T(X0-60,58,m.label,13);
    const span=view.sel.b-view.sel.a+1;
    const timeTitle=T(X0-60,82,`Zone ${state.zone} · model timesteps ${view.sel.a}–${view.sel.b}${view.bw>1?` · means over bins of ${view.bw} timesteps`:''}`,14,{'font-weight':'bold'});
    $('page-context').textContent=`${D.scenarios.length} scenario${D.scenarios.length===1?'':'s'}, ${D.times.length.toLocaleString()} model timesteps, ${m.zones.length} zones`;
    if(!panels.length)T(X0,TOP+40,'No panel selected. Tick a panel in the controls.',14,{fill:'#637285'});
    // Shared power scale across the dispatch panels (default) keeps their heights comparable.
    const stagePanels=panels.filter(p=>p.kind==='stage');let shared=null;
    if(state.shared&&stagePanels.length>1){const ex=stagePanels.map(p=>extent(p.st));shared=[Math.min(...ex.map(e=>e[0])),Math.max(...ex.map(e=>e[1]))];}
    const xt=niceTicks(view.sel.a,view.sel.b+1,8,true);
    panels.forEach((p,pi)=>{
      const g=E('g',{'data-panel':p.kind==='stage'?p.stage.id:'price'}),top=p.top,h=p.h,last=pi===panels.length-1;
      let lo,hi,title;
      if(p.kind==='stage'){[lo,hi]=shared??extent(p.st);title=`${p.stage.label}: dispatch by plant type [${unit}]`;}
      else{const v=[...view.price].filter(Number.isFinite);lo=v.length?Math.min(...v):0;hi=v.length?Math.max(...v):1;title=`Day-ahead price [${D.priceUnit}]`;}
      const pad=(hi-lo||Math.abs(hi)||1)*.04,yt=niceTicks(lo-(p.kind==='price'?pad:lo<0?pad:0),hi+pad,p.kind==='price'?3:5);
      const Y=v=>top+h-(v-yt.lo)/(yt.hi-yt.lo)*h,Yraw=v=>Y(v*(p.kind==='stage'?f:1));p.Y=Y;p.lo=yt.lo;p.hi=yt.hi;
      T(X0,top-12,title,14,{'font-weight':'bold'},g);
      const clip=E('clipPath',{id:`clip-${pi}`},defs);E('rect',{x:X0,y:top,width:PW,height:h},clip);
      for(const v of yt.ticks){const yy=Y(v);E('line',{x1:X0,x2:X1,y1:yy,y2:yy,stroke:v===0?'#8796a6':'#e3e8ee','stroke-width':v===0?1:.8},g);T(X0-8,yy+4,tickText(v,yt.step),11,{'text-anchor':'end',fill:'#637285'},g);}
      for(const t of xt.ticks){if(t<view.sel.a||t>view.sel.b+1)continue;const xx=X(t);E('line',{x1:xx,x2:xx,y1:top,y2:top+h,stroke:'#eef1f5','stroke-width':.8},g);
        E('line',{x1:xx,x2:xx,y1:top+h,y2:top+h+4,stroke:'#8796a6','stroke-width':.8},g);if(last)T(xx,top+h+18,fmt(t,0),11,{'text-anchor':'middle',fill:'#637285'},g);}
      const plot=E('g',{'clip-path':`url(#clip-${pi})`},g);
      if(p.kind==='stage'){
        for(const b of p.st.bands){
          const color=COLORS[b.c.series];
          E('path',{d:stepArea(b.lower,b.upper,Yraw),fill:color,'fill-opacity':b.cap?.45:1,stroke:color,'stroke-opacity':b.cap?0:1,'stroke-width':.35,'stroke-linejoin':'round','data-series':D.series[b.c.series].id,'data-side':b.c.side},plot);
          // The rule along the cap's lower edge is the top of the balance.
          if(b.cap)E('path',{d:stepLine(b.lower,Yraw),fill:'none',stroke:INK,'stroke-opacity':.6,'stroke-width':.9,'data-cap-rule':'true'},plot);
        }
        if(state.show.load)E('path',{d:stepLine(view.load,Yraw),fill:'none',stroke:INK,'stroke-width':1.7,'stroke-dasharray':'6 4','data-load':'true'},plot);
      }else E('path',{d:stepLine(view.price,Y),fill:'none',stroke:'#24496d','stroke-width':1.8,'data-price':'true'},plot);
      E('rect',{x:X0,y:top,width:PW,height:h,fill:'none',stroke:'#c3ced8'},g);
      const hit=E('rect',{x:X0,y:top,width:PW,height:h,fill:'transparent','data-hit':pi},g);
      hit.addEventListener('pointermove',ev=>hover(ev,p));hit.addEventListener('pointerleave',()=>{if(!brush){hideTooltip();frame.cross.replaceChildren();}});
      hit.addEventListener('pointerdown',ev=>startBrush(ev,p));
    });
    if(panels.length)T(X0+PW/2,bottom+36,'Model timestep',12,{'text-anchor':'middle',fill:'#455267'});
    const cross=E('g',{'pointer-events':'none','data-crosshair':'true'});frame.cross=cross;
    frame.brush=E('rect',{y:TOP,height:Math.max(0,bottom-TOP),fill:'#24496d','fill-opacity':.12,stroke:'#24496d','stroke-opacity':.5,'pointer-events':'none',visibility:'hidden'});
    drawLegend(legend,panels,H);
    // Footnote: binning, deviations of a stack from the load, gaps.
    const notes=[];
    for(const s of view.stages)if(state.show[s.id]&&s.residual>Math.max(1,1e-6*m.peak))notes.push(`${s.label}: stack differs from the load by up to ${fmt(s.residual,1)} MW in the saved results (balance terms without saved tables, e.g. prosumer demand).`);
    notes.push('Steps span each saved model timestep; timesteps without saved results stay empty. Curtailment cap: unused available renewable energy, not part of the balance.');
    notes.forEach((n,i)=>{const t=T(X0-60,H-14-(notes.length-1-i)*15,n,11,{fill:'#687587'});const l=t.getComputedTextLength();if(l>W-X0)t.setAttribute('font-size',11*(W-X0)/l);});
    for(const [label,width,size] of [[subtitle,W-X0,13],[timeTitle,W-X0,14]]){const l=label.getComputedTextLength();if(l>width)label.setAttribute('font-size',size*width/l);}
    energyTable();
    Object.assign(svg.dataset,{ready:'true',scenario:m.id,zone:state.zone,start:view.sel.a,end:view.sel.b,bin:view.bw,unit,panels:panels.map(p=>p.kind==='stage'?p.stage.id:'price').join(',')});
  }
  function drawLegend(legend,panels,H){
    const g=E('g',{'data-legend':'true'}),rows=[];
    for(const i of legend)rows.push({label:D.series[i].label,color:COLORS[i],cap:D.series[i].cap,series:D.series[i].id});
    if(state.show.load&&panels.some(p=>p.kind==='stage'))rows.push({label:'Load',line:'6 4'});
    if(panels.some(p=>p.kind==='price'))rows.push({label:'Day-ahead price',line:'',color:'#24496d'});
    if(!rows.length)return;
    T(LEGX,TOP-12,'Legend',14,{'font-weight':'bold'},g);
    const step=Math.max(13,Math.min(19,(H-TOP-40)/rows.length));
    rows.forEach((r,i)=>{
      const y=TOP+6+i*step,e=E('g',{'data-legend-series':r.series??r.label},g);
      if(r.line!==undefined)E('line',{x1:LEGX,x2:LEGX+16,y1:y,y2:y,stroke:r.color??INK,'stroke-width':1.8,'stroke-dasharray':r.line},e);
      else{E('rect',{x:LEGX,y:y-6,width:16,height:11,rx:2,fill:r.color,'fill-opacity':r.cap?.45:1,stroke:'#00000026','stroke-width':.6},e);if(r.cap)E('line',{x1:LEGX,x2:LEGX+16,y1:y+5,y2:y+5,stroke:INK,'stroke-opacity':.6,'stroke-width':.9},e);}
      const t=T(LEGX+23,y+4,r.label,Math.min(12,step-2),{},e),l=t.getComputedTextLength(),room=W-LEGX-30;if(l>room)t.setAttribute('font-size',Math.min(12,step-2)*room/l);
    });
  }
  function hover(ev,p){
    if(loading||!view)return;const pt=svgPoint(ev);
    if(brush){moveBrush(pt);return;}
    const k=Math.max(0,Math.min(view.n-1,Math.floor((pt[0]-X0)/PW*(view.sel.b+1-view.sel.a)/view.bw)));
    const cross=frame.cross;cross.replaceChildren();const x0=bx0(k),x1=bx1(k),top=frame.panels[0].top,bottom=frame.panels.at(-1).top+frame.panels.at(-1).h;
    if(x1-x0>=3)E('rect',{x:x0,y:top,width:x1-x0,height:bottom-top,fill:INK,'fill-opacity':.08},cross);
    else E('line',{x1:(x0+x1)/2,x2:(x0+x1)/2,y1:top,y2:bottom,stroke:INK,'stroke-opacity':.55,'stroke-width':1},cross);
    const f=factor(),d=state.unit==='GW'?3:1,u=state.unit,rows=[],val=v=>Number.isFinite(v)?`${fmt(v*f,d)} ${u}`:'no saved result';
    const price=view.price?view.price[k]:NaN,load=view.load[k];
    if(p.kind==='stage'){
      const s=p.stage,cols=[...s.cols].filter(c=>!D.series[c.series].cap||state.show.cap);
      if(!s.present[k])rows.push({label:'No saved result',value:''});
      else{
        const up=cols.filter(c=>c.side>0).sort((a,b)=>b.series-a.series),down=cols.filter(c=>c.side<0).sort((a,b)=>a.series-b.series);
        for(const group of [up,down]){let any=false;for(const c of group){const v=c.values[k];if(Math.abs(v)<=TOL)continue;any=true;rows.push({label:D.series[c.series].label,value:val(v),color:COLORS[c.series],pale:D.series[c.series].cap});}if(any)rows.push('sep');}
      }
      rows.push({label:'Load',value:val(load)});
      if(view.price)rows.push({label:'Day-ahead price',value:Number.isFinite(price)?`${fmt(price)} ${D.priceUnit}`:'no saved price'});
      showTooltip(ev,`${s.label} · ${binLabel(k)}`,rows);
    }else{
      rows.push({label:'Day-ahead price',value:Number.isFinite(price)?`${fmt(price)} ${D.priceUnit}`:'no saved price',color:'#24496d'},{label:'Load',value:val(load)});
      showTooltip(ev,`Zone ${state.zone} · ${binLabel(k)}`,rows);
    }
  }
  function svgPoint(ev){const p=svg.createSVGPoint();p.x=ev.clientX;p.y=ev.clientY;const q=p.matrixTransform(svg.getScreenCTM().inverse());return [q.x,q.y];}
  const timeAt=x=>view.sel.a+Math.max(0,Math.min(1,(x-X0)/PW))*(view.sel.b+1-view.sel.a);
  // Brush: drag across any panel to zoom into that time window.
  function startBrush(ev,p){if(ev.button!==0||loading||!view)return;const pt=svgPoint(ev);brush={x:pt[0],id:ev.pointerId,moved:false};svg.setPointerCapture(ev.pointerId);hideTooltip();frame.cross.replaceChildren();}
  function moveBrush(pt){const a=Math.max(X0,Math.min(brush.x,pt[0])),b=Math.min(X1,Math.max(brush.x,pt[0]));if(b-a>4)brush.moved=true;const r=frame.brush;r.setAttribute('x',a);r.setAttribute('width',Math.max(0,b-a));r.setAttribute('visibility','visible');}
  svg.addEventListener('pointermove',ev=>{if(brush)moveBrush(svgPoint(ev));});
  svg.addEventListener('pointerup',ev=>{
    if(!brush)return;const b=brush;brush=null;frame.brush.setAttribute('visibility','hidden');if(!b.moved)return;
    const x=svgPoint(ev)[0],t0=Math.floor(timeAt(Math.min(b.x,x))),t1=Math.ceil(timeAt(Math.max(b.x,x)))-1;
    if(t1>=t0){setWindow(t0,Math.max(t0,t1));updateData();}
  });
  svg.addEventListener('pointercancel',()=>{brush=null;if(frame)frame.brush.setAttribute('visibility','hidden');});
  function energyTable(){
    const head=$('energy-head'),body=$('energy-table');head.replaceChildren();body.replaceChildren();
    // A difference is only meaningful over the same saved timesteps in both stages.
    const f=factor(),u=`${state.unit}h`,hours=D.intervalHours,stages=view.stages,both=stages.length===2,
      same=both&&stages[0].window.length===stages[1].window.length&&stages[0].window.every((t,i)=>t===stages[1].window[i]);
    $('energy-title').textContent=`Energy over selection [${u}]`;
    const tr=document.createElement('tr');for(const label of ['Series',...stages.map(s=>s.id==='Redispatch'?'After redisp.':s.label),...(both?['Δ']:[])]){const th=document.createElement('th');th.textContent=label;tr.append(th);}head.append(tr);
    const ids=new Set();for(const s of stages)for(const c of s.cols)ids.add(c.series);
    const row=(label,values,color,cls)=>{const r=document.createElement('tr');if(cls)r.className=cls;const a=document.createElement('td');if(color){const sw=document.createElement('span');sw.className='sw';sw.style.background=color;a.append(sw);}a.append(label);r.append(a);for(const v of values){const td=document.createElement('td');td.textContent=v;r.append(td);}body.append(r);};
    const show=v=>Number.isFinite(v)?fmt(v,state.unit==='GW'?2:0):'–';
    for(const i of [...ids].sort((a,b)=>a-b)){
      const vals=stages.map(s=>{const cs=s.cols.filter(c=>c.series===i);return cs.length?cs.reduce((a,c)=>a+c.energy,0)*hours*f:NaN;});
      if(vals.every(v=>!Number.isFinite(v)||Math.abs(v)<TOL*f*hours))continue;
      row(D.series[i].label,[...vals.map(show),...(both?[same?show(vals[0]-vals[1]):'–']:[])],COLORS[i]);
    }
    const loads=stages.map(s=>s.loadEnergy*hours*f);row('Load',[...loads.map(show),...(both?[same?show(loads[0]-loads[1]):'–']:[])],null,'total');
    row('Saved timesteps',[...stages.map(s=>fmt(s.count,0)),...(both?['']:[])]);
    $('energy-note').textContent=`Net energy per series; charging and net exports count negative. ${both?(same?'Δ: after redispatch minus day-ahead.':'Δ omitted: the stages have different saved timesteps in this window.'):''}`;
    if(view.price)row(`Mean day-ahead price [${D.priceUnit}]`,[...stages.map(s=>s.id==='DayAhead'?(Number.isFinite(view.priceMean)?fmt(view.priceMean):'–'):''),...(both?['']:[])]);
  }
  $('scenario').onchange=()=>{state.scenario=Number($('scenario').value);syncScenario();const t=meta().times;setWindow(t[0],t.at(-1));updateData();};
  $('zone').onchange=()=>{state.zone=$('zone').value;updateData();};
  for(const id of ['range-start','range-end'])$(id).onchange=updateData;
  $('full-range').onclick=()=>{const t=meta().times;setWindow(t[0],t.at(-1));updateData();};
  function shift(direction){
    let sel;try{sel=selection();}catch{return;}const t=meta().times,len=sel.b-sel.a+1;
    let a=sel.a+direction*len;a=Math.max(t[0],Math.min(a,t.at(-1)-len+1));setWindow(a,a+len-1);updateData();
  }
  $('previous-window').onclick=()=>shift(-1);$('next-window').onclick=()=>shift(1);
  $('unit').onchange=()=>{state.unit=$('unit').value;hideTooltip();render();};
  for(const key of ['Redispatch','DayAhead','price','load','cap'])$('show-'+key).onchange=()=>{state.show[key]=$('show-'+key).checked;hideTooltip();render();};
  $('shared-scale').onchange=()=>{state.shared=$('shared-scale').checked;render();};
  function exportSvg(){
    const clone=svg.cloneNode(true);clone.setAttribute('xmlns',NS);clone.setAttribute('width',String(W));clone.setAttribute('height',String(frame.H));clone.style.opacity='1';
    const fs=E('style',{},clone.querySelector('defs'));fs.textContent=`@font-face{font-family:PlotFont;src:url(data:font/ttf;base64,${fontData.regular})}@font-face{font-family:PlotFont;font-weight:bold;src:url(data:font/ttf;base64,${fontData.bold})}`;
    clone.querySelectorAll('[data-hit],[data-crosshair]').forEach(e=>e.remove());clone.querySelectorAll('rect[visibility="hidden"]').forEach(e=>e.remove());
    const metadata=E('metadata',{},clone);metadata.textContent=JSON.stringify({scenario:meta().id,zone:state.zone,start:view.sel.a,end:view.sel.b,binWidth:view.bw,unit:state.unit,panels:frame.panels.map(p=>p.kind==='stage'?p.stage.id:'price'),sharedScale:state.shared,loadSource:D.loadSource,priceSource:D.priceSource,colorSource:D.colorSource});
    return '<?xml version="1.0" encoding="UTF-8"?>\n'+new XMLSerializer().serializeToString(clone);
  }
  function download(blob,name){const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(url),2000);}
  $('export-view').onclick=async()=>{
    if(loading||!view)return;const button=$('export-view'),format=$('export-format').value;button.disabled=true;$('status').textContent='Preparing current view…';
    try{
      const source=exportSvg(),H=frame.H,name=`dispatch_${meta().id}_${state.zone}_t${view.sel.a}-${view.sel.b}_${state.unit}`.replace(/[<>:"/\\|?*]/g,'_');
      if(format==='svg')download(new Blob([source],{type:'image/svg+xml;charset=utf-8'}),name+'.svg');
      else if(format==='png'){
        const url=URL.createObjectURL(new Blob([source],{type:'image/svg+xml;charset=utf-8'})),img=new Image();
        try{await new Promise((resolve,reject)=>{img.onload=resolve;img.onerror=()=>reject(new Error('PNG rendering failed'));img.src=url;});const c=document.createElement('canvas');c.width=3*W;c.height=Math.round(3*H);c.getContext('2d').drawImage(img,0,0,c.width,c.height);const blob=await new Promise(resolve=>c.toBlob(resolve,'image/png'));if(!blob)throw new Error('PNG export failed');download(blob,name+'.png');}finally{URL.revokeObjectURL(url);}
      }else{
        const pw=840,ph=840*H/W,doc=new window.jspdf.jsPDF({orientation:pw>ph?'landscape':'portrait',unit:'pt',format:[pw,ph],compress:true});
        doc.addFileToVFS('Plot-Regular.ttf',fontData.regular);doc.addFont('Plot-Regular.ttf','PlotFont','normal');doc.addFileToVFS('Plot-Bold.ttf',fontData.bold);doc.addFont('Plot-Bold.ttf','PlotFont','bold');
        const el=new DOMParser().parseFromString(source,'image/svg+xml').documentElement;
        const holder=document.createElement('div');holder.style.cssText=`position:fixed;left:-10000px;width:${W}px`;holder.append(el);document.body.append(holder);
        try{await doc.svg(el,{x:0,y:0,width:pw,height:ph});doc.setProperties({title:'Dispatch and day-ahead prices',subject:`${meta().id} ${state.zone} ${view.sel.a}-${view.sel.b}`});download(doc.output('blob'),name+'.pdf');}finally{holder.remove();}
      }
      $('status').textContent=`${format.toUpperCase()} exported.`;
    }catch(e){$('status').textContent=e.message;}finally{button.disabled=loading||!view;}
  };
  syncScenario();{const t=meta().times;setWindow(t[0],t.at(-1));}
  updateData();
})();
