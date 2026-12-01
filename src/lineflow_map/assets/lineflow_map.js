/* Standalone SVG map. All input data and geography are embedded in the HTML. */
(() => {
  'use strict';
  const D = JSON.parse(document.getElementById('map-data').textContent);
  // In a catalog iframe the parent selects the year; a one-option scenario
  // control here would misleadingly appear to be that same selector.
  if(D.scenarios.length===1&&window.self!==window.top)document.getElementById('scenario').closest('label').hidden=true;
  // Comparisons need a second scenario on the same network.
  if(D.scenarios.length<2)document.getElementById('reference-field').hidden=true;
  const scenarioMeta=D.scenarios;
  const seriesMeta=D.series;
  const fontData=JSON.parse(document.getElementById('map-fonts').textContent);
  const fontsReady=Promise.all([['regular','normal'],['bold','bold']].map(async([key,weight])=>{
    const font=new FontFace('NetworkMapFont',`url(data:font/ttf;base64,${fontData[key]})`,{weight});
    document.fonts.add(await font.load());
  }));
  let framesAtTime=[],pairsAtTime=[],notice='',loading=true,loadVersion=0,metricLoading=false;
  const intervalHours=D.intervalHours??1;
  const STALE=Symbol('stale');
  const selectionCache=new Map(),compareCache=new Map();
  const blockCache=new Map();
  const timeLookup=seriesMeta.map(s=>new Map(s.chunks.flatMap(b=>b.times.map((t,i)=>[t,{id:b.id,index:i}]))));
  const $ = id => document.getElementById(id);
  const svg = $('figure'), NS = 'http://www.w3.org/2000/svg';
  const P = {x:48,y:112,w:1024,h:626};
  const fmt = (v, digits=2) => Number(v).toLocaleString('en-GB',{minimumFractionDigits:digits,maximumFractionDigits:digits});
  const signed = v => `${Math.abs(v)<0.0000005?'':v>0?'+':'−'}${fmt(Math.abs(v)<0.0000005?0:Math.abs(v))}`;
  const capacityText = v => v==null?'not recorded':`${fmt(v)} MW`;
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
  const state={time:D.initialTime,scenario:D.initialScenario,reference:-1,market:D.initialMarketState,focus:D.lines.findIndex(l=>l.id===D.initialLine),nodeMode:'netinput',scope:'all',scale:'common',nodeLabels:false,lineLabels:false,dc:true,lineWidth:D.lineWidth??1,
    metric:'flow',threshold:90,timeMode:'single',showNodes:true,start:D.times[0],end:D.times.at(-1)};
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
  const compareMode=()=>state.reference>=0;
  const refMeta=()=>scenarioMeta[state.reference];
  // Absolute result of the selected scenario; in compare mode selected() is its difference to the reference.
  const absolute = () => framesAtTime.find(s=>s&&s.scenarioIndex===state.scenario&&s.marketIndex===state.market);
  const selected = () => compareMode()?pairsAtTime[state.market]??null:absolute();
  const utilization=(flow,capacity)=>flow!=null&&Number.isFinite(flow)&&Number.isFinite(capacity)&&capacity>0?100*Math.abs(flow)/capacity:null;
  const UTILIZATION=[[0,[35,122,132]],[50,[75,166,155]],[75,[232,204,103]],[90,[237,145,54]],[100,[215,76,53]],[120,[137,28,54]]];
  const palette=(value,stops)=>{
    if(value<=stops[0][0])return rgb(stops[0][1]);
    for(let i=1;i<stops.length;i++)if(value<=stops[i][0])return rgb(mix(stops[i-1][1],stops[i][1],(value-stops[i-1][0])/(stops[i][0]-stops[i-1][0])));
    return rgb(stops.at(-1)[1]);
  };
  // Hours above the threshold reuse the utilization colours, anchored at the same percentages of the
  // selection's hours (e.g. above the threshold during 90 % of the hours = 90 % loading colour).
  const hoursColour=(value,limit)=>palette(100*Math.max(0,value)/(limit||1),UTILIZATION);
  const lineColour=(value,limit)=>value==null?'#7e8c9b':state.metric==='flow'||compareMode()?diverge(value,limit):state.metric==='utilization'?palette(value,UTILIZATION):hoursColour(value,limit);
  const metricUnit=()=>state.metric==='flow'?'MW':state.metric==='utilization'?(compareMode()?'percentage points':'%'):'h';
  const metricText=value=>value==null?'unavailable':compareMode()?`${signed(value)} ${metricUnit()}`:`${fmt(value)} ${metricUnit()}`;
  const optional=(value,unit='MW')=>value==null?'unavailable':`${signed(value)} ${unit}`;
  const directionText=(flow,line)=>flow==null?'not recorded':Math.abs(flow)<1e-6?(state.timeMode==='average'?'No net mean direction (flows may cancel)':'No flow (below 10⁻⁶ MW)'):`${D.nodes[flow>0?line.from:line.to].id} → ${D.nodes[flow>0?line.to:line.from].id}`;
  const countsFor=s=>s.stats;
  const isAverage=()=>state.timeMode==='average';
  const period=()=>isAverage()?`Timesteps ${state.start}–${state.end} · n = ${selected()?.records??0}${compareMode()?' common':''}`:`Model timestep ${state.time}`;
  function metricLines(s,dc=false){
    const n=dc?D.dcLines.length:D.lines.length;
    if(state.metric==='flow')return (dc?s.dcFlow:s.lineFlow)??Array(n).fill(null);
    if(state.metric==='utilization')return dc?s.dcUtilization:s.lineUtilization;
    return dc?s.dcHours:s.lineHours;
  }
  const coverageText=(s,i,dc=false)=>{
    const stats=countsFor(s);if(!stats)return 'unavailable';
    const valid=(dc?stats.dcValid:stats.acValid)[i];
    return `${fmt(valid*intervalHours)} of ${fmt(stats.records*intervalHours)} saved hours have flow and positive capacity`;
  };
  // Contributions use each scenario's own PTDF; a difference subtracts the reference's contributions.
  const nodeContribution = (s,l=state.focus) => {
    if(l<0)return [];
    if(s.diff){const b=nodeContribution(s.b,l);return nodeContribution(s.a,l).map((v,i)=>v-b[i]);}
    return s.acInjection.map((v,i)=>v*s.ptdf[l][i]);
  };
  const nodalValues = s => s.netInput??s.acInjection;
  const nodalQuantity = s => s.netInput===null?'ACINJECTION':'NETINPUT';
  // Values of the selected node mode; null when net redispatch is not recorded throughout the selection.
  const nodeValues = s => state.nodeMode==='attribution'?nodeContribution(s):state.nodeMode==='redispatch'?s.redispatchNet:nodalValues(s);
  const dataValues=()=>{
    const s=selected(),nodes=nodeValues(s)??Array(D.nodes.length).fill(0);
    const compare=state.scale==='common'?(compareMode()?pairsAtTime:framesAtTime).filter(Boolean):[s];
    const lineValues=compare.flatMap(sc=>[...metricLines(sc).filter((_,i)=>visibleLine(i)),...(state.dc?metricLines(sc,true):[])]).filter(v=>v!=null);
    const lineMax=Math.max(0,...lineValues.map(Math.abs));
    const nodeMax=Math.max(0,...compare.flatMap(sc=>(nodeValues(sc)??[]).map(Math.abs)));
    const lineLimit=compareMode()?niceLimit(lineMax):state.metric==='utilization'?Math.max(100,niceLimit(lineMax)):state.metric==='hours'?Math.max(intervalHours,...compare.map(sc=>sc.records*intervalHours)):niceLimit(lineMax);
    return {nodes,lines:metricLines(s),dc:metricLines(s,true),lineLimit,nodeLimit:niceLimit(nodeMax),lineZero:lineMax<1e-6,lineUnavailable:!lineValues.length,nodeZero:nodeMax<1e-6};
  };
  const option=(sel,value,label)=>{const o=document.createElement('option');o.value=value;o.textContent=label;sel.appendChild(o);};
  scenarioMeta.forEach((s,i)=>option($('scenario'),i,s.label));
  scenarioMeta.forEach((s,i)=>option($('reference'),i,s.label));$('reference').value='-1';
  $('timestep').min=D.times[0];$('timestep').max=D.times.at(-1);
  $('timestep').value=String(state.time);
  D.marketStates.forEach((m,i)=>option($('market-state'),i,m.label));
  $('market-state').value=String(state.market);$('scenario').value=String(state.scenario);
  option($('focus'),-1,'No line selected');
  D.lines.forEach((l,i)=>option($('focus'),i,`${l.id} (${D.nodes[l.from].zone}–${D.nodes[l.to].zone})`));
  $('focus').value=String(state.focus);
  for(const id of ['range-start','range-end']){$(id).min=D.times[0];$(id).max=D.times.at(-1);}
  $('range-start').value=state.start;$('range-end').value=state.end;
  $('time-slider').max=D.times.length-1;$('time-slider').value=D.times.indexOf(state.time);
  async function readBlock(id){
    if(blockCache.has(id)){const value=blockCache.get(id);blockCache.delete(id);blockCache.set(id,value);return value;}
    if(typeof DecompressionStream==='undefined')throw new Error('This browser lacks gzip decompression. Open the HTML in a current Chrome, Edge, Firefox or Safari.');
    const text=$(id).textContent.trim(),raw=atob(text),bytes=Uint8Array.from(raw,c=>c.charCodeAt(0));
    const stream=new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
    const buffer=await new Response(stream).arrayBuffer(),headerLength=new DataView(buffer).getUint32(0,true);
    const header=JSON.parse(new TextDecoder().decode(new Uint8Array(buffer,4,headerLength)));
    const start=Math.ceil((4+headerLength)/8)*8,values=new DataView(buffer,start);
    const unpack=(spec,count)=>spec?Array.from({length:spec[1]},(_,i)=>values.getFloat64((spec[0]+i)*8,true)):new Array(count).fill(0);
    const frames=header.frames.map(f=>({...f,netInput:f.netInputAvailable===false?null:unpack(f.netInput,D.nodes.length),acInjection:unpack(f.acInjection,D.nodes.length),
      lineFlow:unpack(f.lineFlow,D.lines.length),dcFlow:f.dcAvailable?unpack(f.dcFlow,D.dcLines.length):null,
      redispatchUp:f.redispatchAvailable?unpack(f.redispatchUp,D.nodes.length):null,redispatchDown:f.redispatchAvailable?unpack(f.redispatchDown,D.nodes.length):null}));
    blockCache.set(id,frames);
    while(blockCache.size>Math.max(8,seriesMeta.length*2))blockCache.delete(blockCache.keys().next().value);
    return frames;
  }
  function expandFrame(frame,meta){
    const scenario=scenarioMeta[meta.scenarioIndex],marketIndex=D.marketStates.findIndex(s=>s.id===meta.marketState);
    return {...frame,id:scenario.id,label:scenario.label,scenarioIndex:meta.scenarioIndex,
      lineCapacity:frame.lineCapacity??scenario.lineCapacity??[],dcCapacity:frame.dcCapacity??scenario.dcCapacity??[],
      seriesIndex:seriesMeta.indexOf(meta),marketIndex,marketState:meta.marketState,marketLabel:D.marketStates[marketIndex].label,ptdf:scenario.ptdf};
  }
  function selection(){
    const start=state.timeMode==='single'?$('timestep').valueAsNumber:$('range-start').valueAsNumber;
    const end=state.timeMode==='single'?start:$('range-end').valueAsNumber;
    if(!Number.isSafeInteger(start)||!Number.isSafeInteger(end)||start>end||start<D.times[0]||end>D.times.at(-1))throw new Error(`Choose an inclusive timestep range within ${D.times[0]}–${D.times.at(-1)}, with From ≤ To.`);
    if(state.timeMode==='single'&&!D.times.includes(start))throw new Error('No saved results at this model timestep.');
    let threshold=$('utilization-threshold').valueAsNumber;
    if(!Number.isFinite(threshold)||threshold<0){if(state.metric==='hours')throw new Error('Choose a finite utilization threshold of 0% or greater.');threshold=state.threshold;}
    return {start,end,threshold};
  }
  // Mean quantities of one scenario/state series over the selection, optionally
  // restricted to `allowed` times (the timesteps shared with a reference scenario).
  async function aggregateSeries(si,sel,allowed,version){
      const meta=seriesMeta[si],scenario=scenarioMeta[meta.scenarioIndex],L=D.lines.length,C=D.dcLines.length,N=D.nodes.length;
      const sum={flow:new Float64Array(L),absFlow:new Float64Array(L),ac:new Float64Array(N),net:new Float64Array(N),cap:new Float64Array(L),util:new Float64Array(L),dc:new Float64Array(C),dcAbs:new Float64Array(C),dcCap:new Float64Array(C),dcUtil:new Float64Array(C),rdUp:new Float64Array(N),rdDown:new Float64Array(N)};
      const stats={acAbove:new Uint32Array(L),dcAbove:new Uint32Array(C),acValid:new Uint32Array(L),dcValid:new Uint32Array(C),records:0,netRecords:0,redispatchRecords:0,capValid:new Uint32Array(L),dcCapValid:new Uint32Array(C),dcFlowValid:new Uint32Array(C)};
      const sources=new Set();
      for(const chunk of meta.chunks){
        const indices=chunk.times.flatMap((t,i)=>sel.start<=t&&t<=sel.end&&(!allowed||allowed.has(t))?[i]:[]);if(!indices.length)continue;
        const frames=await readBlock(chunk.id);if(version!==loadVersion)return STALE;
        for(const j of indices){
          const f=frames[j],acCapacity=f.lineCapacity??scenario.lineCapacity??[],dcCapacity=f.dcCapacity??scenario.dcCapacity??[];
          stats.records++;if(f.lineFlowSource)sources.add(f.lineFlowSource);
          for(let n=0;n<N;n++){sum.ac[n]+=f.acInjection[n];if(f.netInput!==null)sum.net[n]+=f.netInput[n];}
          if(f.netInput!==null)stats.netRecords++;
          if(f.redispatchUp!==null){stats.redispatchRecords++;for(let n=0;n<N;n++){sum.rdUp[n]+=f.redispatchUp[n];sum.rdDown[n]+=f.redispatchDown[n];}}
          for(let i=0;i<L;i++){
            sum.flow[i]+=f.lineFlow[i];sum.absFlow[i]+=Math.abs(f.lineFlow[i]);
            const cap=acCapacity[i];if(Number.isFinite(cap)&&cap>=0){sum.cap[i]+=cap;stats.capValid[i]++;}
            const u=utilization(f.lineFlow[i],cap);if(u!==null){sum.util[i]+=u;stats.acValid[i]++;if(u>sel.threshold)stats.acAbove[i]++;}
          }
          for(let i=0;i<C;i++){
            const flow=f.dcFlow?.[i],cap=dcCapacity[i];
            if(flow!=null){sum.dc[i]+=flow;sum.dcAbs[i]+=Math.abs(flow);stats.dcFlowValid[i]++;}
            if(Number.isFinite(cap)&&cap>=0){sum.dcCap[i]+=cap;stats.dcCapValid[i]++;}
            const u=utilization(flow,cap);if(u!==null){sum.dcUtil[i]+=u;stats.dcValid[i]++;if(u>sel.threshold)stats.dcAbove[i]++;}
          }
        }
      }
      if(!stats.records)return null;
      const mean=(values,counts)=>Array.from(values,(v,i)=>{const count=typeof counts==='number'?counts:counts[i];return count?v/count:null;});
      const hours=(above,valid)=>Array.from(above,(v,i)=>valid[i]>0?v*intervalHours:null);
      // Net redispatch is shown only when recorded at every selected observation; gaps never become zero.
      const redispatch=stats.redispatchRecords===stats.records,up=redispatch?mean(sum.rdUp,stats.records):null,down=redispatch?mean(sum.rdDown,stats.records):null;
      const frame={netInput:stats.netRecords===stats.records?mean(sum.net,stats.records):null,acInjection:mean(sum.ac,stats.records),lineFlow:mean(sum.flow,stats.records),lineCapacity:mean(sum.cap,stats.capValid),
        dcFlow:stats.dcFlowValid.some(n=>n>0)?mean(sum.dc,stats.dcFlowValid):null,dcCapacity:mean(sum.dcCap,stats.dcCapValid),lineFlowSource:[...sources].sort().join(' + '),
        lineUtilization:mean(sum.util,stats.acValid),dcUtilization:mean(sum.dcUtil,stats.dcValid),lineHours:hours(stats.acAbove,stats.acValid),dcHours:hours(stats.dcAbove,stats.dcValid),
        absoluteFlow:mean(sum.absFlow,stats.records),dcAbsoluteFlow:mean(sum.dcAbs,stats.dcFlowValid),
        redispatchUp:up,redispatchDown:down,redispatchNet:redispatch?up.map((v,i)=>v-down[i]):null,records:stats.records,stats};
      return expandFrame(frame,meta);
  }
  async function aggregateSelection(sel,version){
    const key=JSON.stringify([sel.start,sel.end,sel.threshold]);
    if(selectionCache.has(key))return selectionCache.get(key);
    const result=[];
    for(let si=0;si<seriesMeta.length;si++){
      const frame=await aggregateSeries(si,sel,null,version);if(frame===STALE)return null;
      result.push(frame);
      $('load-status').textContent=`Reading selection: ${si+1} of ${seriesMeta.length} scenario/state series…`;
    }
    if(version!==loadVersion)return null;
    if(!result.some(Boolean))throw new Error('No saved observations in the selected timeframe.');
    selectionCache.set(key,result);while(selectionCache.size>4)selectionCache.delete(selectionCache.keys().next().value);
    return result;
  }
  const subtract=(a,b)=>a&&b?Array.from(a,(v,i)=>v==null||b[i]==null?null:v-b[i]):null;
  // Selected scenario minus reference for one market state, both averaged over their common timesteps.
  function differenceFrame(a,b){
    return {diff:true,a,b,id:a.id,label:`${a.label} − ${b.label}`,scenarioIndex:a.scenarioIndex,marketIndex:a.marketIndex,marketState:a.marketState,marketLabel:a.marketLabel,
      records:a.records,lineFlowSource:a.lineFlowSource,lineCapacity:a.lineCapacity,dcCapacity:a.dcCapacity,
      lineFlow:subtract(a.lineFlow,b.lineFlow),dcFlow:subtract(a.dcFlow,b.dcFlow),lineUtilization:subtract(a.lineUtilization,b.lineUtilization),dcUtilization:subtract(a.dcUtilization,b.dcUtilization),
      lineHours:subtract(a.lineHours,b.lineHours),dcHours:subtract(a.dcHours,b.dcHours),absoluteFlow:subtract(a.absoluteFlow,b.absoluteFlow),
      netInput:subtract(a.netInput,b.netInput),acInjection:subtract(a.acInjection,b.acInjection),redispatchNet:subtract(a.redispatchNet,b.redispatchNet)};
  }
  async function comparePairs(sel,version){
    const key=JSON.stringify([sel.start,sel.end,sel.threshold,state.scenario,state.reference]);
    if(compareCache.has(key))return compareCache.get(key);
    const pairs=[];
    for(const market of D.marketStates){
      const ia=seriesMeta.findIndex(s=>s.scenarioIndex===state.scenario&&s.marketState===market.id),ib=seriesMeta.findIndex(s=>s.scenarioIndex===state.reference&&s.marketState===market.id);
      if(ia<0||ib<0){pairs.push(null);continue;}
      const shared=new Set(seriesMeta[ib].times),common=new Set(seriesMeta[ia].times.filter(t=>sel.start<=t&&t<=sel.end&&shared.has(t)));
      if(!common.size){pairs.push(null);continue;}
      const a=await aggregateSeries(ia,sel,common,version);if(a===STALE)return null;
      const b=await aggregateSeries(ib,sel,common,version);if(b===STALE)return null;
      pairs.push(differenceFrame(a,b));
    }
    if(version!==loadVersion)return null;
    compareCache.set(key,pairs);while(compareCache.size>4)compareCache.delete(compareCache.keys().next().value);
    return pairs;
  }
  async function updateData(){
    const version=++loadVersion;loading=true;$('export-view').disabled=true;svg.style.opacity='.35';delete svg.dataset.ready;
    $('single-controls').hidden=state.timeMode!=='single';$('range-controls').hidden=state.timeMode!=='average';$('threshold-controls').hidden=state.metric!=='hours';
    $('load-status').classList.remove('error');$('load-status').textContent='Reading the selected timeframe…';
    try{
      const sel=selection();await fontsReady;const frames=await aggregateSelection(sel,version);if(version!==loadVersion||frames===null)return;
      framesAtTime=frames;Object.assign(state,sel);
      state.time=state.timeMode==='single'?sel.start:D.times.find(t=>sel.start<=t&&t<=sel.end);
      $('timestep').value=state.time;$('time-slider').value=D.times.indexOf(state.time);
      $('previous-time').disabled=state.time===D.times[0];$('next-time').disabled=state.time===D.times.at(-1);
      notice='';updateAvailability();
      if(compareMode()){
        const pairs=await comparePairs(sel,version);if(version!==loadVersion||pairs===null)return;
        pairsAtTime=pairs;
        if(!pairs[state.market]){state.reference=-1;notice+=' No common saved timesteps with the reference in this market state; showing absolute values.';}
      }else pairsAtTime=[];
      updateReferenceOptions();updateNodeOptions();loading=false;svg.style.opacity='1';$('export-view').disabled=false;delete svg.dataset.error;delete svg.dataset.metricError;render();
    }catch(error){if(version!==loadVersion)return;$('load-status').classList.add('error');$('load-status').textContent=error.message;$('range-status').textContent=error.message;svg.dataset.error=error.message;svg.dataset.metricError=error.message;}
  }
  function refreshMetric(){return updateData();}
  function updateAvailability(){
    let changed=false;
    if(!framesAtTime.some(s=>s&&s.marketIndex===state.market)){state.market=framesAtTime.find(Boolean).marketIndex;changed=true;}
    if(!absolute()){state.scenario=framesAtTime.find(s=>s&&s.marketIndex===state.market).scenarioIndex;changed=true;}
    [...$('market-state').options].forEach((o,i)=>{o.disabled=!framesAtTime.some(s=>s&&s.marketIndex===i);o.textContent=D.marketStates[i].label+(o.disabled?' (unavailable)':'');});
    [...$('scenario').options].forEach((o,i)=>{o.disabled=!framesAtTime.some(s=>s&&s.scenarioIndex===i&&s.marketIndex===state.market);o.textContent=scenarioMeta[i].label+(o.disabled?' (unavailable)':'');});
    $('market-state').value=String(state.market);$('scenario').value=String(state.scenario);
    if(changed)notice+=' Selected an available result.';
    if(compareMode()&&!referenceAvailable(state.reference)){state.reference=-1;notice+=' The reference scenario is unavailable for this selection; showing absolute values.';}
  }
  const referenceAvailable=i=>i!==state.scenario&&framesAtTime.some(s=>s&&s.scenarioIndex===i&&s.marketIndex===state.market);
  function updateReferenceOptions(){
    [...$('reference').options].forEach(o=>{
      const i=Number(o.value);if(i<0)return;
      o.disabled=!referenceAvailable(i);o.textContent=scenarioMeta[i].label+(i===state.scenario?' (selected scenario)':o.disabled?' (unavailable)':'');
    });
    $('reference').value=String(state.reference);
  }
  function updateNodeOptions(){
    const available=!!selected()?.redispatchNet,o=$('node-mode').querySelector('option[value="redispatch"]');
    o.disabled=!available;o.textContent='Net nodal redispatch'+(available?'':' (not recorded)');
    if(!available&&state.nodeMode==='redispatch'){state.nodeMode='netinput';$('node-mode').value='netinput';notice+=' Net nodal redispatch is not recorded throughout this selection; showing nodal values instead.';}
  }
  function loadTime(t){state.timeMode='single';$('time-mode').value='single';$('timestep').value=t;return updateData();}

  E('rect',{width:1120,height:920,fill:'white'});
  const defs=E('defs');
  E('rect',{x:P.x,y:P.y,width:P.w,height:P.h},E('clipPath',{id:'map-clip'},defs));
  const gradient=E('linearGradient',{id:'line-gradient'},defs);
  E('stop',{offset:'0%','stop-color':'#2366a6'},gradient);
  E('stop',{offset:'50%','stop-color':'#edf1f5'},gradient);
  E('stop',{offset:'100%','stop-color':'#ce581f'},gradient);
  const utilizationGradient=E('linearGradient',{id:'utilization-gradient'},defs);
  const hoursGradient=E('linearGradient',{id:'hours-gradient'},defs);
  UTILIZATION.filter(([value])=>value<=100).forEach(([value,color])=>E('stop',{offset:`${value}%`,'stop-color':rgb(color)},hoursGradient));
  T(58,38,'Line flows by market state',25,{'font-weight':'bold'});
  const subtitle=T(58,65,'',15,fillAttrs('#47596e'));
  const focusCaption=T(58,88,'',13,fillAttrs('#47596e'));
  function fillAttrs(fill){return {fill};}
  E('rect',{x:P.x,y:P.y,width:P.w,height:P.h,fill:'#f1f5f8',stroke:'#bfc9d5','stroke-width':1});
  const clipped=E('g',{'clip-path':'url(#map-clip)'});
  const landGroup=E('g',{},clipped),gridGroup=E('g',{},clipped),dcGroup=E('g',{},clipped),lineGroup=E('g',{},clipped),arrowGroup=E('g',{'pointer-events':'none'},clipped),nodeGroup=E('g',{},clipped),labelGroup=E('g',{},clipped);
  const edgeTicks=E('g');
  const landPaths=countries.map(c=>E('path',{fill:'#fcfcfa',stroke:'#b6c0c9','stroke-width':.8,'fill-rule':'evenodd','pointer-events':'none'},landGroup));
  const dcPaths=D.dcLines.map((l,i)=>{
    const el=E('path',{fill:'none',stroke:'#7e8c9b','stroke-width':2.4,'stroke-dasharray':'6 4','data-dc-line':l.id,'pointer-events':'stroke'},dcGroup);
    el.addEventListener('pointermove',ev=>showDcTooltip(ev,i));
    el.addEventListener('pointerleave',hideTooltip);return el;
  });

  // Group physical endpoints, not only node IDs: buses at the same coordinates
  // and mixed AC/DC connections need separate, stable lanes too.
  const coordinateKey=D.nodes.map(n=>`${Math.round(n.lon*1e6)/1e6},${Math.round(n.lat*1e6)/1e6}`);
  const acRoutes=D.lines.map((line,index)=>({line,index,type:'ac'})),dcRoutes=D.dcLines.map((line,index)=>({line,index,type:'dc'}));
  const parallels=new Map();
  for(const route of [...acRoutes,...dcRoutes]){
    const a=coordinateKey[route.line.from],b=coordinateKey[route.line.to],key=[a,b].sort().join('|');
    route.canonical=a<=b?1:-1;route.group=key;route.coincident=a===b;
    if(!parallels.has(key))parallels.set(key,[]);parallels.get(key).push(route);
  }
  for(const group of parallels.values())group.forEach((route,i)=>{route.rank=i;route.count=group.length;});
  const lineGeometries=new Array(D.lines.length);
  const halos=[],linePaths=[],hits=[],lineLabels=[];
  const flowArrows=D.lines.map(l=>E('path',{'data-flow-arrow':l.id,stroke:'white','stroke-width':.6,'pointer-events':'none'},arrowGroup));
  const dcArrows=D.dcLines.map(l=>E('path',{'data-dc-flow-arrow':l.id,stroke:'white','stroke-width':.6,'pointer-events':'none'},arrowGroup));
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
  const lineLegend=T(555,812,'Recorded line flow (MW)',14,{'font-weight':'bold'});
  const colourBar=E('rect',{x:555,y:827,width:410,height:13,fill:'url(#line-gradient)',stroke:'#c4cdd7','stroke-width':.5});
  const loTick=T(555,859,'',12),zeroTick=T(760,859,'0',12,{'text-anchor':'middle'}),hiTick=T(965,859,'',12,{'text-anchor':'end'});
  const scaleNote=T(555,884,'',11,fillAttrs('#687587'));
  const metricNote=T(555,902,'',10.5,fillAttrs('#687587'));
  const nodeLegend=E('g');
  const tooltip=$('tooltip');
  let lastValues=null,drag=null,dragged=false,frame=0;
  function showTooltip(ev,lines){tooltip.textContent=lines.join('\n');tooltip.style.display='block';const x=Math.min(ev.clientX+15,innerWidth-330);tooltip.style.left=`${Math.max(8,x)}px`;tooltip.style.top=`${Math.max(8,Math.min(ev.clientY+14,innerHeight-tooltip.offsetHeight-10))}px`;}
  function hideTooltip(){tooltip.style.display='none';}
  // Selected scenario (a), reference (b) and their difference for one AC or DC line.
  function comparisonLines(s,i,dc,line){
    const flow=x=>dc?x.dcFlow?.[i]:x.lineFlow[i],util=x=>(dc?x.dcUtilization:x.lineUtilization)[i],hours=x=>(dc?x.dcHours:x.lineHours)[i];
    const pct=v=>v==null?'utilization unavailable':`${fmt(v)}%`,hoursText=v=>v==null?'unavailable':`${fmt(v)} h`,quantity=dc?'DCLINEFLOW':(s.a.lineFlowSource||'LINEFLOW');
    return [`${s.a.label}: ${optional(flow(s.a))} · ${pct(util(s.a))}`,`${s.b.label}: ${optional(flow(s.b))} · ${pct(util(s.b))}`,
      `${isAverage()?'Mean signed ':''}${quantity} difference: ${optional(flow(s))}`,`Direction of difference: ${directionText(flow(s),line)}`,
      `${isAverage()?'Mean utilization':'Utilization'} difference: ${optional(util(s),'percentage points')}`,
      ...(state.metric==='hours'?[`Hours above ${fmt(state.threshold)}%: ${s.a.label} ${hoursText(hours(s.a))}, ${s.b.label} ${hoursText(hours(s.b))}, difference ${optional(hours(s),'h')}`]:[]),
      `${isAverage()?'Mean line capacity':'Line capacity'} (${s.a.label}): ${capacityText((dc?s.dcCapacity:s.lineCapacity)[i])}`,period()];
  }
  function showDcTooltip(ev,i){
    if(loading||metricLoading||drag)return;const l=D.dcLines[i],s=selected(),head=`${l.id}: ${D.nodes[l.from].id} → ${D.nodes[l.to].id}`;
    if(s.diff){showTooltip(ev,[head,...comparisonLines(s,i,true,l)]);return;}
    const value=s.dcFlow?.[i],pct=s.dcUtilization[i];showTooltip(ev,[head,`${isAverage()?'Mean signed':'Saved'} DCLINEFLOW: ${value==null?'not recorded':signed(value)+' MW'}`,`Direction: ${directionText(value,l)}`,`${isAverage()?'Mean line capacity':'Line capacity'}: ${capacityText(s.dcCapacity[i])}`,`${isAverage()?'Mean utilization':'Utilization'}: ${pct===null?'unavailable':fmt(pct)+'%'}`,...(state.metric==='hours'?[`Hours above ${fmt(state.threshold)}%: ${metricText(metricLines(s,true)[i])}`]:[]),coverageText(s,i,true),period()]);
  }
  function showLineTooltip(ev,i){if(drag||loading||metricLoading)return;const l=D.lines[i],s=selected(),sum=nodeContribution(s,i).reduce((a,b)=>a+b,0),pct=s.lineUtilization[i];
    if(s.diff){showTooltip(ev,[`${l.id}: ${D.nodes[l.from].id} → ${D.nodes[l.to].id}`,...comparisonLines(s,i,false,l),`Sum of contribution differences: ${signed(sum)} MW`]);return;}showTooltip(ev,[`${l.id}: ${D.nodes[l.from].id} → ${D.nodes[l.to].id}`,`${isAverage()?'Mean signed':'Saved'} ${s.lineFlowSource||'LINEFLOW'}: ${signed(s.lineFlow[i])} MW`,`Direction: ${directionText(s.lineFlow[i],l)}`,`${isAverage()?'Mean line capacity':'Line capacity'}: ${capacityText(s.lineCapacity[i])}`,`${isAverage()?'Mean utilization':'Utilization'}: ${pct===null?'unavailable':fmt(pct)+'%'}`,...(state.metric==='hours'?[`Hours above ${fmt(state.threshold)}%: ${metricText(metricLines(s)[i])}`]:[]),coverageText(s,i),period(),`Sum of nodal contributions: ${signed(sum)} MW`,`Reconstruction error: ${(s.lineFlow[i]-sum).toExponential(2)} MW`]);}
  function showNodeTooltip(ev,i){
    if(drag||loading||metricLoading)return;const s=selected(),head=`${D.nodes[i].id} (${D.nodes[i].zone})`,mean=isAverage()?'Mean ':'';
    if(s.diff){
      const a=s.a,b=s.b,row=(name,f)=>`${name}: ${a.label} ${optional(f(a))}, ${b.label} ${optional(f(b))}, difference ${optional(f(s))}`;
      showTooltip(ev,[head,row(`${mean}NETINPUT`,x=>x.netInput?.[i]),row(`${mean}ACINJECTION`,x=>x.acInjection[i]),
        ...(a.redispatchNet||b.redispatchNet?[row(`${mean}net redispatch`,x=>x.redispatchNet?.[i])]:[]),
        ...(state.focus<0?[]:[row(`${D.lines[state.focus].id} contribution`,x=>nodeContribution(x)[i])]),period()]);
      return;
    }
    showTooltip(ev,[head,`${isAverage()?'Mean':'Saved'} NETINPUT: ${s.netInput===null?'not available throughout selection':signed(s.netInput[i])+' MW'}`,`${isAverage()?'Mean':'Saved'} ACINJECTION: ${signed(s.acInjection[i])} MW`,
      ...(s.redispatchNet?[`${mean}net redispatch: ${signed(s.redispatchNet[i])} MW (upward ${fmt(s.redispatchUp[i])} MW, downward ${fmt(s.redispatchDown[i])} MW)`]:[]),
      ...(state.focus<0?[]:[`${D.lines[state.focus].id} PTDF: ${s.ptdf[state.focus][i].toFixed(6)} MW/MW`,`${D.lines[state.focus].id} contribution to lineflow: ${signed(nodeContribution(s)[i])} MW`]),period()]);
  }
  function chooseLine(i){state.focus=i;$('focus').value=String(i);if(i<0){if(state.nodeMode==='attribution'){state.nodeMode='netinput';$('node-mode').value='netinput';}state.scope='all';$('line-scope').value='all';}hideTooltip();render();}
  function routeGeometry(route){const l=route.line,a=point(positions[l.from]),b=point(positions[l.to]),dx=b[0]-a[0],dy=b[1]-a[1],len=Math.hypot(dx,dy);
    // Shrink spacing with the overview. Bound the midpoint bend by both the
    // endpoint distance and a small screen-space budget, even in large groups.
    const zoomScale=Math.min(1,initial.w/view.w);
    if(route.coincident){
      // Only physically coincident endpoints get loops. Fan them around the
      // bus instead of growing a larger radius for each additional connection.
      const r=22*zoomScale,angle=-Math.PI/2+route.rank*2*Math.PI/route.count;
      const ux=Math.cos(angle),uy=Math.sin(angle),vx=-uy*.85,vy=ux*.85;
      const c=[a[0]+r*(ux+vx),a[1]+r*(uy+vy)],e=[b[0]+r*(ux-vx),b[1]+r*(uy-vy)];
      const at=t=>[(1-t)**3*a[0]+3*(1-t)**2*t*c[0]+3*(1-t)*t*t*e[0]+t**3*b[0],(1-t)**3*a[1]+3*(1-t)**2*t*c[1]+3*(1-t)*t*t*e[1]+t**3*b[1]];
      return {d:`M${a}C${c} ${e} ${b}`,at,mid:at(.5),tangent:t=>[3*(1-t)**2*(c[0]-a[0])+6*(1-t)*t*(e[0]-c[0])+3*t*t*(b[0]-e[0]),3*(1-t)**2*(c[1]-a[1])+6*(1-t)*t*(e[1]-c[1])+3*t*t*(b[1]-e[1])]};
    }
    const maxBend=Math.min(24*zoomScale,.18*len);
    const spacing=route.count>1?Math.min(8*zoomScale,2*maxBend/(route.count-1)):0;
    const off=2*(route.rank-(route.count-1)/2)*spacing*route.canonical;
    const c=[(a[0]+b[0])/2-dy/len*off,(a[1]+b[1])/2+dx/len*off];
    return {d:`M${a}Q${c} ${b}`,mid:[.25*a[0]+.5*c[0]+.25*b[0],.25*a[1]+.5*c[1]+.25*b[1]],
      at:t=>[(1-t)**2*a[0]+2*(1-t)*t*c[0]+t*t*b[0],(1-t)**2*a[1]+2*(1-t)*t*c[1]+t*t*b[1]],
      tangent:t=>[2*(1-t)*(c[0]-a[0])+2*t*(b[0]-c[0]),2*(1-t)*(c[1]-a[1])+2*t*(b[1]-c[1])]};}
  function flowArrow(el,line,flow,geom,color,visible,focused=false){
    const sign=flow==null||Math.abs(flow)<1e-6?0:Math.sign(flow),t=sign>0?.62:.38;
    const [x,y]=geom.at(t),[dx,dy]=geom.tangent(t),angle=Math.atan2(sign*dy,sign*dx)*180/Math.PI;
    // Arrowheads need room: hidden on routes shorter than 20 px on screen (except the inspected line)
    // and never longer than 35 % of the route, so dense overviews show lines instead of triangles.
    const p0=geom.at(0),pm=geom.at(.5),p1=geom.at(1),len=Math.hypot(pm[0]-p0[0],pm[1]-p0[1])+Math.hypot(p1[0]-pm[0],p1[1]-pm[1]);
    const head=Math.min((focused?10:7)*Math.max(.5,strokeScale),.35*len);
    Object.assign(el.dataset,{direction:String(sign),from:sign===0?'':D.nodes[sign>0?line.from:line.to].id,to:sign===0?'':D.nodes[sign>0?line.to:line.from].id,flow:flow??'',angle});
    el.setAttribute('d',`M${head*.55},0 L${-head*.65},${head*.55} L${-head*.4},0 L${-head*.65},${-head*.55} Z`);
    el.setAttribute('transform',`translate(${x},${y}) rotate(${angle})`);el.setAttribute('fill',color);el.setAttribute('stroke-width',.6*Math.min(1,strokeScale));
    el.setAttribute('stroke',state.metric==='flow'||compareMode()?'white':'#736b85');
    el.setAttribute('display',visible&&sign!==0&&Math.hypot(dx,dy)>1e-9&&(len>=20||focused)?'inline':'none');
  }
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
    if(loading||metricLoading||!selected())return;
    const s=selected(),v=dataValues();lastValues=v;nodeScale=densityScale();strokeScale=nodeScale*state.lineWidth;
    const longSubtitle=`${s.label} · ${s.marketLabel} · ${period()}`;
    subtitle.textContent=longSubtitle;subtitle.setAttribute('font-size','15');
    const titleWidth=subtitle.getComputedTextLength();if(titleWidth>1004)subtitle.setAttribute('font-size',Math.max(8,15*1004/titleWidth));
    $('page-context').textContent=`${scenarioMeta.length} scenarios · ${D.times.length.toLocaleString()} saved timesteps · ${D.lines.length} AC lines`;
    const ref=compareMode()?refMeta().label:'',arrowText=compareMode()?`direction of the ${isAverage()?'mean ':''}flow difference to ${ref}`:isAverage()?'mean signed flow over this range':'selected timestep flow';
    const metricName=state.metric==='flow'?(isAverage()?'mean signed flow':'recorded flow'):state.metric==='utilization'?(isAverage()?'mean utilization':'utilization'):`hours above ${fmt(state.threshold)}%`;
    focusCaption.textContent=state.focus<0?`No line selected. Arrows: ${arrowText}.`:`${D.lines[state.focus].id}: ${metricName}${compareMode()?` difference to ${ref}`:''} ${metricText(v.lines[state.focus])}.`;
    focusCaption.setAttribute('font-size',13);if(focusCaption.getComputedTextLength()>1004)focusCaption.setAttribute('font-size',Math.max(8,13*1004/focusCaption.getComputedTextLength()));
    $('node-mode').options[1].disabled=state.focus<0;$('line-scope').options[1].disabled=state.focus<0;
    const missing=state.end-state.start+1-s.records;
    const coverage=compareMode()?`Compared with ${ref} in the same market state.`:`${framesAtTime.filter(sc=>sc&&sc.marketIndex===state.market).length} of ${scenarioMeta.length} scenarios available in this state.`;
    $('load-status').textContent=`${s.records}${compareMode()?' common':''} saved observation${s.records===1?'':'s'} (${fmt(s.records*intervalHours)} h)${missing?`; ${fmt(missing,0)} missing indices excluded`:''}. ${coverage}${notice}`;
    $('range-status').textContent=(state.metric==='flow'?(isAverage()?'Arithmetic mean of signed flow over the selected observations.':'Recorded signed flow at this timestep.'):state.metric==='utilization'?(isAverage()?'Mean of each observation’s absolute flow / capacity × 100.':'Absolute flow / capacity × 100 at this timestep.'):`Counts only observations in this selection with utilization strictly above ${fmt(state.threshold)}%.`)+(compareMode()?' Differences: selected scenario minus reference.':'');
    $('node-mode').disabled=!state.showNodes;$('node-labels').disabled=!state.showNodes;
    landPaths.forEach((el,i)=>el.setAttribute('d',countries[i].polygons.map(poly=>poly.map(pathRing).join('')).join('')));
    grid();
    dcPaths.forEach((el,i)=>{const l=D.dcLines[i],value=v.dc[i],geom=routeGeometry(dcRoutes[i]),color=lineColour(value,v.lineLimit);el.setAttribute('d',geom.d);el.setAttribute('stroke-width',2.4*strokeScale);el.setAttribute('display',state.dc?'inline':'none');el.setAttribute('stroke',color);el.setAttribute('data-value',value??'');
      Object.assign(el.dataset,{parallelGroup:dcRoutes[i].group,lane:dcRoutes[i].rank,parallelCount:dcRoutes[i].count});
      flowArrow(dcArrows[i],l,s.dcFlow?.[i],geom,color,state.dc);
    });
    D.lines.forEach((l,i)=>{
      const geom=routeGeometry(acRoutes[i]);lineGeometries[i]=geom;
      [linePaths[i],hits[i],halos[i]].forEach(el=>{el.setAttribute('d',geom.d);el.setAttribute('display',visibleLine(i)?'inline':'none');});
      const color=lineColour(v.lines[i],v.lineLimit);
      linePaths[i].setAttribute('stroke',color);
      linePaths[i].setAttribute('stroke-width',(i===state.focus?4.2:2.6)*strokeScale);hits[i].setAttribute('stroke-width',Math.max(6,12*Math.min(1,strokeScale)));
      linePaths[i].setAttribute('data-value',v.lines[i]??'');
      Object.assign(linePaths[i].dataset,{parallelGroup:acRoutes[i].group,lane:acRoutes[i].rank,parallelCount:acRoutes[i].count});
      flowArrow(flowArrows[i],l,s.lineFlow[i],geom,color,visibleLine(i),i===state.focus);
      halos[i].setAttribute('opacity',i===state.focus?.75:0);halos[i].setAttribute('stroke-width',4.2*strokeScale+2.8);
      const show=visibleLine(i)&&(state.lineLabels||i===state.focus);
      lineLabels[i].setAttribute('display',show?'inline':'none');lineLabels[i].setAttribute('x',geom.mid[0]+5);lineLabels[i].setAttribute('y',geom.mid[1]-5);
      lineLabels[i].textContent=state.metric==='flow'?l.id:`${l.id} · ${metricText(v.lines[i])}`;
    });
    D.nodes.forEach((n,i)=>{
      const [x,y]=point(positions[i]),val=cleanZero(v.nodes[i]),ratio=Math.min(1,Math.abs(val)/v.nodeLimit);
      nodeCircles[i].setAttribute('cx',x);nodeCircles[i].setAttribute('cy',y);nodeCircles[i].setAttribute('r',Math.max(1.2,Math.sqrt(7+ratio*(22**2-7))*nodeScale));nodeCircles[i].setAttribute('stroke-width',1.2*nodeScale);
      // Upward redispatch (more feed-in) shares the net-outflow colour, downward the net-inflow colour.
      const fill=compareMode()||state.nodeMode==='attribution'?diverge(val,v.nodeLimit):state.nodeMode==='redispatch'?(val>0?'#20846b':val<0?'#b64b5c':'#9da8b5'):val>0?'#b64b5c':val<0?'#20846b':'#9da8b5';
      nodeCircles[i].setAttribute('fill',fill);nodeCircles[i].setAttribute('fill-opacity',.9);nodeCircles[i].setAttribute('data-value',v.nodes[i]);
      nodeCircles[i].setAttribute('aria-label',`${n.id}: ${signed(v.nodes[i])} MW`);
      nodeCircles[i].setAttribute('display',state.showNodes?'inline':'none');
      nodeLabels[i].setAttribute('x',x+7);nodeLabels[i].setAttribute('y',y-8);nodeLabels[i].setAttribute('display',state.showNodes&&state.nodeLabels?'inline':'none');
    });
    placeNodeLabels();
    const signedMetric=state.metric==='flow'||compareMode();
    lineLegend.textContent=compareMode()?(state.metric==='flow'?`${isAverage()?'Mean signed flow':'Flow'} difference to ${ref} (MW)`:state.metric==='utilization'?`${isAverage()?'Mean utilization':'Utilization'} difference to ${ref} (percentage points)`:`Difference in hours above ${fmt(state.threshold)}% to ${ref} (h)`)
      :state.metric==='flow'?(isAverage()?'Mean signed line flow (MW)':'Recorded line flow (MW)'):state.metric==='utilization'?(isAverage()?'Mean line utilization (%)':'Line utilization (%)'):`Hours above ${fmt(state.threshold)}% utilization (h)`;
    lineLegend.setAttribute('font-size',14);if(lineLegend.getComputedTextLength()>410)lineLegend.setAttribute('font-size',14*410/lineLegend.getComputedTextLength());
    utilizationGradient.replaceChildren();for(const [value,color] of UTILIZATION)if(value<=v.lineLimit)E('stop',{offset:`${100*value/v.lineLimit}%`,'stop-color':rgb(color)},utilizationGradient);
    if(v.lineLimit>120)E('stop',{offset:'100%','stop-color':rgb(UTILIZATION.at(-1)[1])},utilizationGradient);
    colourBar.setAttribute('fill',v.lineUnavailable?'#7e8c9b':signedMetric&&v.lineZero?'#d4dbe2':signedMetric?'url(#line-gradient)':state.metric==='utilization'?'url(#utilization-gradient)':'url(#hours-gradient)');
    loTick.textContent=signedMetric&&v.lineZero?'':signedMetric?`−${fmt(v.lineLimit,v.lineLimit<1?2:0)}`:'0';hiTick.textContent=signedMetric&&v.lineZero?'':`${signedMetric?'+':''}${fmt(v.lineLimit,v.lineLimit<1?2:0)}${signedMetric?'':' '+metricUnit()}`;
    zeroTick.setAttribute('x',!signedMetric&&state.metric==='utilization'&&v.lineLimit>100?555+410*100/v.lineLimit:760);
    zeroTick.textContent=v.lineUnavailable?'No valid capacity/flow observations':signedMetric?(v.lineZero?(compareMode()?'All differences < 10⁻⁶ in magnitude':'All signed flows < 10⁻⁶ MW in magnitude'):'0'):state.metric==='utilization'&&v.lineLimit>100?'100%':'';
    scaleNote.textContent=compareMode()?`${state.scale==='common'?'Common across market states for this comparison':'Scale fitted to selected comparison'} · orange: higher · blue: lower than reference`
      :state.metric==='utilization'?'Teal: lower loading · amber: near capacity · red: ≥100%':state.metric==='hours'?'Scale spans the saved hours in this selection':state.scale==='common'?'Common across scenarios and states in this timeframe':'Scale fitted to selected result';
    metricNote.textContent=`${compareMode()?'Arrows: direction of the flow difference':isAverage()?'Arrows: mean signed flow':'Arrows: selected timestep'}${state.showNodes?' · nodes: same timeframe':' · node circles hidden'}${state.metric==='flow'?'':' · grey: unavailable'}`;
    $('scale-mode').options[0].textContent=compareMode()?'Common across market states':'Common across scenarios and states';
    nodeLegend.replaceChildren();
    $('node-mode').options[0].textContent=`Nodal ${nodalQuantity(s)}`;
    if(!state.showNodes)T(58,812,'Node circles hidden',14,{'font-weight':'bold'},nodeLegend);
    else{
    const mode=state.nodeMode,mean=isAverage();
    const quantity=mode==='attribution'?`contribution to ${D.lines[state.focus].id} lineflow`:mode==='redispatch'?'net nodal redispatch':`nodal ${nodalQuantity(s)}`;
    const [title,entries]=compareMode()?[`${mean?'Mean difference':'Difference'} in ${quantity} to ${ref} (MW)`,[[68,'Lower than reference (−)','#2366a6'],[280,'Higher than reference (+)','#ce581f']]]
      :mode==='attribution'?[`${mean?'Mean contribution':'Contribution'} to ${D.lines[state.focus].id} lineflow (MW)`,[[68,'Negative contribution','#2366a6'],[280,'Positive contribution','#ce581f']]]
      :mode==='redispatch'?[`${mean?'Mean net':'Net'} nodal redispatch (MW)`,[[68,'Downward (−)','#b64b5c'],[280,'Upward (+)','#20846b']]]
      :[`${mean?'Mean nodal':'Nodal'} ${nodalQuantity(s)} (MW)`,[[68,'Net outflow (−)','#20846b'],[280,'Net inflow (+)','#b64b5c']]];
    const nodeTitle=T(58,812,title,14,{'font-weight':'bold'},nodeLegend);
    const nodeTitleWidth=nodeTitle.getComputedTextLength();if(nodeTitleWidth>475)nodeTitle.setAttribute('font-size',14*475/nodeTitleWidth);
    for(const [x,text,color] of entries){
      E('circle',{cx:x,cy:837,r:6,fill:color},nodeLegend);T(x+13,841,text,11,{},nodeLegend);
    }
    if(v.nodeZero)T(58,884,'All node values < 10⁻⁶ MW in magnitude',11,fillAttrs('#687587'),nodeLegend);
    else [0.1,.5,1].forEach((fraction,j)=>{const x=80+j*138,r=Math.max(1.2,Math.sqrt(7+fraction*(22**2-7))*nodeScale);E('circle',{cx:x,cy:882,r,fill:'none',stroke:'#66768b','stroke-width':1.1},nodeLegend);T(x+27,886,fmt(v.nodeLimit*fraction,v.nodeLimit*fraction<1?2:0),11,{},nodeLegend);});
    }
    updateDetails();
    svg.dataset.scenario=s.id;svg.dataset.marketState=s.marketState;svg.dataset.focus=state.focus<0?'':D.lines[state.focus].id;
    svg.dataset.time=state.time;
    svg.dataset.ready='true';svg.dataset.timeMode=state.timeMode;svg.dataset.count=s.records;svg.dataset.nodesVisible=String(state.showNodes);
    svg.dataset.lineMetric=state.metric;svg.dataset.threshold=state.threshold;svg.dataset.rangeStart=state.start;svg.dataset.rangeEnd=state.end;
    svg.dataset.lineLimit=v.lineLimit;svg.dataset.nodeLimit=v.nodeLimit;svg.dataset.reference=compareMode()?refMeta().id:'';svg.dataset.nodeMode=state.nodeMode;
  }
  function placeNodeLabels(){
    if(!state.nodeLabels||!state.showNodes)return;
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
    if(i<0){$('selected-title').textContent='No line selected';$('selected-values').replaceChildren();$('top-description').textContent='Select a line to inspect its capacity and nodal contributions.';$('top-nodes').replaceChildren();return;}
    $('selected-title').textContent=`Inspected line ${l.id}`;
    const sum=nodeContribution(s).reduce((a,b)=>a+b,0);
    if(s.diff){
      const a=s.a,b=s.b,mean=isAverage(),pct=v=>v==null?'unavailable':`${fmt(v)}%`,values=[['From',D.nodes[l.from].id],['To',D.nodes[l.to].id],
        [`${a.label} ${mean?'mean signed flow':'flow'}`,`${signed(a.lineFlow[i])} MW`],[`${b.label} ${mean?'mean signed flow':'flow'}`,`${signed(b.lineFlow[i])} MW`],
        ['Flow difference',`${signed(s.lineFlow[i])} MW`],['Direction of difference',directionText(s.lineFlow[i],l)],
        [`${a.label} ${mean?'mean utilization':'utilization'}`,pct(a.lineUtilization[i])],[`${b.label} ${mean?'mean utilization':'utilization'}`,pct(b.lineUtilization[i])],
        ['Utilization difference',optional(s.lineUtilization[i],'percentage points')]];
      if(state.metric==='hours')values.push([`Hours above ${fmt(state.threshold)}%, difference`,optional(s.lineHours[i],'h')]);
      values.push([`${mean?'Mean line capacity':'Line capacity'} (${a.label})`,capacityText(a.lineCapacity[i])],['Sum of contribution differences',`${signed(sum)} MW`],
        ['Reconstruction error',`${(s.lineFlow[i]-sum).toExponential(2)} MW`],['Timeframe',period()]);
      $('selected-values').replaceChildren();values.forEach(([k,v])=>addRow($('selected-values'),k,v));
      const differences=nodeContribution(s).map((v,j)=>({v,j})).sort((x,y)=>Math.abs(y.v)-Math.abs(x.v));
      $('top-description').textContent=`${mean?'Mean contribution':'Contribution'} to ${l.id} lineflow, ${a.label} minus ${b.label}, signed MW`;
      $('top-nodes').replaceChildren();differences.slice(0,5).forEach(r=>addRow($('top-nodes'),D.nodes[r.j].id,signed(r.v)));
      return;
    }
    const values=[['From',D.nodes[l.from].id],['To',D.nodes[l.to].id],[isAverage()?'Mean signed line flow':'Recorded line flow',`${signed(s.lineFlow[i])} MW`],[isAverage()?'Mean line capacity':'Line capacity',capacityText(s.lineCapacity[i])],['Sum of contributions',`${signed(sum)} MW`],['Reconstruction error',`${(s.lineFlow[i]-sum).toExponential(2)} MW`]];
    if(s.lineFlowSource)values.push(['Flow source',s.lineFlowSource]);
    const pct=s.lineUtilization[i];
    values.push([isAverage()?'Direction of mean flow':'Flow direction',directionText(s.lineFlow[i],l)],[isAverage()?'Mean utilization':'Utilization',pct===null?'unavailable':`${fmt(pct)}%`]);
    if(isAverage())values.push(['Mean absolute line flow',`${fmt(s.absoluteFlow[i])} MW`]);
    if(state.metric==='hours')values.push([`Hours above ${fmt(state.threshold)}%`,metricText(metricLines(s)[i])]);
    values.push(['Timeframe',period()],['Valid utilization coverage',coverageText(s,i)]);
    $('selected-values').replaceChildren();values.forEach(([k,v])=>addRow($('selected-values'),k,v));
    const contributions=nodeContribution(s).map((v,j)=>({v,j})).sort((a,b)=>Math.abs(b.v)-Math.abs(a.v));
    $('top-description').textContent=`${isAverage()?'Mean contribution':'Contribution'} to ${l.id} lineflow, signed MW`;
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
  // Scenario, reference and market state may change availability and comparison data.
  for(const [id,key] of [['scenario','scenario'],['reference','reference'],['market-state','market']])$(id).addEventListener('change',()=>{state[key]=Number($(id).value);hideTooltip();updateData();});
  [['node-mode','nodeMode',String],['line-scope','scope',String],['scale-mode','scale',String]].forEach(([id,key,cast])=>$(id).addEventListener('change',()=>{state[key]=cast($(id).value);hideTooltip();render();}));
  $('focus').addEventListener('change',()=>chooseLine(Number($('focus').value)));
  $('line-metric').addEventListener('change',()=>{state.metric=$('line-metric').value;hideTooltip();refreshMetric();});
  for(const id of ['range-start','range-end','utilization-threshold'])$(id).addEventListener('change',()=>refreshMetric());
  $('full-range').addEventListener('click',()=>{$('range-start').value=D.times[0];$('range-end').value=D.times.at(-1);refreshMetric();});
  [['show-nodes','showNodes'],['node-labels','nodeLabels'],['line-labels','lineLabels'],['show-dc','dc']].forEach(([id,key])=>$(id).addEventListener('change',()=>{state[key]=$(id).checked;render();}));
  let widthTimer=0;$('line-width').addEventListener('input',()=>{state.lineWidth=Number($('line-width').value)/100;$('line-width-value').textContent=`${$('line-width').value}%`;clearTimeout(widthTimer);widthTimer=setTimeout(()=>{hideTooltip();render();},40);});
  // The builder's line_width keyword sets the slider's starting value (default 100 %).
  $('line-width').value=String(Math.round(100*state.lineWidth));$('line-width-value').textContent=`${Math.round(100*state.lineWidth)}%`;
  function exportSvg(){
    const clone=svg.cloneNode(true);clone.setAttribute('xmlns',NS);clone.setAttribute('width','1120');clone.setAttribute('height','920');
    clone.style.opacity='1';
    const fontStyle=document.createElementNS(NS,'style');fontStyle.textContent=`@font-face{font-family:NetworkMapFont;src:url(data:font/ttf;base64,${fontData.regular})} @font-face{font-family:NetworkMapFont;font-weight:bold;src:url(data:font/ttf;base64,${fontData.bold})}`;clone.querySelector('defs').appendChild(fontStyle);
    clone.querySelectorAll('[data-hit-line]').forEach(el=>el.remove());
    clone.querySelectorAll('[tabindex]').forEach(el=>el.removeAttribute('tabindex'));
    const metadata=document.createElementNS(NS,'metadata');metadata.textContent=JSON.stringify({time:isAverage()?null:state.time,timeMode:state.timeMode,sampleCount:selected().records,scenario:selected().id,
      referenceScenario:compareMode()?refMeta().id:null,values:compareMode()?'selected scenario minus reference over common saved timesteps':'absolute',marketState:selected().marketState,focus:state.focus<0?null:D.lines[state.focus].id,lineMetric:state.metric,utilizationThresholdPct:state.threshold,rangeStart:state.start,rangeEnd:state.end,intervalHours,nodeMode:state.nodeMode,nodeCircles:state.showNodes,lineScope:state.scope,scaleMode:state.scale,nodeLabels:state.nodeLabels,lineLabels:state.lineLabels,dcLinks:state.dc,aggregation:'Mean signed flow; mean of per-observation absolute utilization; threshold counts weighted by interval duration; missing observations excluded',viewport:{...view},lineColourLimit:lastValues.lineLimit,nodeMagnitudeLimit:lastValues.nodeLimit});clone.insertBefore(metadata,clone.firstChild);
    return '<?xml version="1.0" encoding="UTF-8"?>\n'+new XMLSerializer().serializeToString(clone);
  }
  function download(blob,name){const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download=name;document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),2000);}
  $('export-view').addEventListener('click',async()=>{
    const button=$('export-view'),format=$('export-format').value;
    if(loading||metricLoading)return;
    const name=`lineflow_${state.metric}_${isAverage()?state.start+'-'+state.end:'t'+state.time}_${selected().id}${compareMode()?'_vs_'+refMeta().id:''}_${selected().marketState}_${state.focus<0?'no-line':D.lines[state.focus].id}_${state.nodeMode}`.replace(/[<>:"/\\|?*]/g,'_');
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
          doc.setProperties({title:'Line flows by market state',subject:element.querySelector('metadata').textContent});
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
  $('time-mode').addEventListener('change',()=>{state.timeMode=$('time-mode').value;updateData();});
  $('timestep').addEventListener('change',()=>loadTime($('timestep').valueAsNumber));
  $('time-slider').addEventListener('input',()=>loadTime(D.times[Number($('time-slider').value)]));
  $('previous-time').onclick=()=>loadTime(D.times[Math.max(0,D.times.indexOf(Number($('timestep').value))-1)]);
  $('next-time').onclick=()=>loadTime(D.times[Math.min(D.times.length-1,D.times.indexOf(Number($('timestep').value))+1)]);
  loadTime(state.time);
})();
