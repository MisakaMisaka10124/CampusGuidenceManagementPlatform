const $=id=>document.getElementById(id), canvas=$('gl')||document.querySelector('canvas'), fxCanvas=$('fx'), fxCtx=fxCanvas?fxCanvas.getContext('2d'):null, fallbackImg=$('fallback');
const gl=canvas.getContext('webgl2',{antialias:true,alpha:false})||canvas.getContext('webgl2');
const ASSET_VER='?v=14';
const FOV_Y=48*Math.PI/180;
const MIN_DIST=28, MAX_DIST=430;
const MIN_PITCH=0.16, MAX_PITCH=1.10;
const SKY_CX=0, SKY_CZ=140;

// Hero destination pose: dead-center facing North Front Gate plaza & Central Main Building
const HERO_YAW=2.7624, HERO_PITCH=0.29, HERO_DIST=215, HERO_TX=4, HERO_TY=10, HERO_TZ=-215;
// Initial Top-Down South-Up plan view pose (screen top = +Z South dorms/arts/courts, screen bottom = -Z North Gate & Main Building)
const TOP_YAW=Math.PI, TOP_PITCH=1.495, TOP_DIST=760, TOP_TX=6, TOP_TY=8, TOP_TZ=85;

// 95 wall-aligned 3D oriented building boxes [ux,uz,u0,u1,v0,v1,y0,y1,bid] + measured roof heights
const OBBS=[[0.92897,0.37015,-136.5,-104.2,-149.5,-121.9,0.0,34.5,"main"],[0.92897,0.37015,-93.1,-24.5,-149.5,-121.9,0.0,42.2,"main"],[0.92897,0.37015,-127.4,-70.0,-145.0,-126.5,0.5,39.9,"main"],[0.92897,0.37015,-32.3,-20.5,-149.5,-121.9,0.0,33.8,"main"],[0.92897,0.37015,-132.5,-100.1,-148.8,-122.6,39.5,47.0,"main"],[0.92897,0.37015,-98.5,-66.1,-148.8,-122.6,39.5,46.9,"main"],[0.92897,0.37015,-64.4,-32.4,-148.8,-122.6,39.5,47.0,"main"],[0.92897,0.37015,-91.4,-65.6,-156.2,-144.8,0.1,9.8,"main"],[-0.92897,-0.37015,66.8,90.2,114.3,125.9,0.0,6.7,"main"],[0.92897,0.37015,-91.4,-65.6,-126.6,-115.2,7.5,9.8,"main"],[0.92897,0.37015,-32.5,-24.5,-149.3,-122.1,1.5,25.0,"main"],[0.92897,0.37015,-66.4,-34.1,-149.3,-122.1,1.2,27.9,"main"],[0.92897,0.37015,-134.5,-102.1,-149.3,-122.1,1.2,25.8,"main"],[0.92897,0.37015,-100.5,-68.7,-144.7,-126.7,1.4,27.9,"main"],[0.92897,0.37015,26.0,41.5,-154.4,-122.0,0.0,29.5,"east"],[0.92897,0.37015,-8.5,38.4,-188.4,-148.1,0.0,24.8,"east"],[0.92897,0.37015,-10.1,22.3,-188.4,-163.4,0.0,24.8,"east"],[0.92897,0.37015,19.5,38.4,-106.4,-84.0,0.0,22.1,"east"],[0.92897,0.37015,18.3,38.4,-153.1,-88.0,0.0,24.5,"east"],[0.92897,0.37015,17.9,22.3,-85.9,-84.0,0.0,22.1,"east"],[-0.37015,0.92897,-142.7,-128.7,-46.9,-39.6,0.0,7.8,"east"],[0.37015,-0.92897,119.9,151.5,15.4,44.4,29.5,37.6,"east"],[0.92897,0.37015,14.9,44.9,-146.2,-125.2,29.5,36.8,"east"],[0.92897,0.37015,-19.5,1.7,-169.0,-136.7,0.0,16.1,"east"],[0.92897,0.37015,-19.4,1.7,-134.8,-132.1,0.0,16.3,"east"],[0.92897,0.37015,-198.5,-166.7,-187.5,-121.4,0.0,28.4,"west"],[0.92897,0.37015,-195.4,-148.5,-188.4,-148.1,0.0,24.8,"west"],[0.92897,0.37015,-161.4,-146.9,-188.4,-169.4,0.0,24.8,"west"],[0.92897,0.37015,-195.4,-174.9,-106.4,-84.0,0.0,22.1,"west"],[0.92897,0.37015,-195.4,-176.5,-123.3,-88.0,0.0,24.5,"west"],[0.92897,0.37015,-194.4,-176.0,-119.3,-88.0,0.1,18.7,"west"],[0.37015,-0.92897,128.7,142.7,-203.9,-196.6,0.0,7.8,"west"],[0.37015,-0.92897,119.9,151.5,-201.4,-172.4,29.5,37.6,"west"],[0.92897,0.37015,-201.9,-171.9,-146.2,-125.2,29.5,36.8,"west"],[0.92897,0.37015,-158.7,-137.6,-134.8,-132.1,0.0,16.3,"west"],[0.92897,0.37015,-158.7,-137.5,-169.0,-136.7,0.0,16.1,"west"],[0.92897,0.37015,-187.8,-177.2,-96.6,-89.4,21.1,21.6,"wings"],[0.92897,0.37015,-198.2,-175.6,-148.9,-123.4,21.1,28.7,"wings"],[0.92897,0.37015,-191.8,-167.3,-183.0,-150.6,21.1,21.6,"wings"],[0.92897,0.37015,-161.7,-151.2,-183.0,-172.4,21.1,21.6,"wings"],[0.92897,0.37015,20.2,30.8,-96.6,-89.4,21.1,21.6,"wings"],[0.92897,0.37015,18.6,37.5,-148.9,-123.4,21.1,28.7,"wings"],[0.92897,0.37015,-5.8,0.7,-183.0,-172.4,21.1,21.6,"wings"],[0.92897,0.37015,6.3,34.8,-183.0,-150.6,21.1,21.6,"wings"],[0.99979,-0.02059,-99.5,-84.9,154.7,187.3,0.0,23.7,"home"],[0.99979,-0.02059,-99.0,-85.5,189.6,221.4,0.2,18.6,"home"],[0.99979,-0.02059,-53.7,-39.2,154.7,187.3,0.0,23.7,"home"],[0.99979,-0.02059,-53.2,-39.7,189.6,221.4,0.2,18.6,"home"],[0.99979,-0.02059,-85.0,-53.4,153.9,172.3,0.0,6.9,"home"],[0.99979,-0.02059,-6.2,8.4,183.1,215.7,0.0,23.7,"dorm2"],[0.99979,-0.02059,-5.6,7.9,218.0,249.8,0.2,18.6,"dorm2"],[0.99979,-0.02059,39.6,54.2,183.1,215.7,0.0,23.7,"dorm2"],[0.99979,-0.02059,40.1,53.7,218.0,249.8,0.2,18.6,"dorm2"],[0.99979,-0.02059,8.3,39.9,182.3,200.7,0.0,6.9,"dorm2"],[0.99979,-0.02059,-86.6,-70.0,326.5,359.2,0.0,23.8,"home3"],[0.99979,-0.02059,-86.6,-70.0,361.6,383.6,0.0,23.8,"home3"],[0.02059,0.99979,384.3,400.6,29.9,62.4,0.0,23.8,"home3"],[0.72152,0.6924,210.4,232.1,311.0,331.9,0.0,23.5,"home3"],[0.99979,-0.02059,25.4,42.0,326.6,359.3,0.0,23.8,"dorm4"],[0.99979,-0.02059,25.4,42.0,361.7,383.7,0.0,23.8,"dorm4"],[0.02059,0.99979,384.3,400.5,-21.4,11.2,0.0,23.8,"dorm4"],[0.6924,-0.72152,-264.1,-242.4,279.1,300.0,0.0,23.5,"dorm4"],[0.99979,-0.02059,-183.1,-158.2,301.5,329.6,0.0,11.4,"cafe"],[0.99979,-0.02059,-162.3,-136.9,350.9,375.0,0.0,8.8,"cafe"],[0.99979,-0.02059,61.4,80.6,312.6,342.5,0.0,13.6,"arts"],[0.99979,-0.02059,61.4,93.6,380.1,397.9,0.0,13.2,"arts"],[0.99979,-0.02059,61.4,134.5,233.2,282.8,0.0,15.2,"arts"],[0.99979,-0.02059,61.4,80.6,276.6,308.3,0.0,13.6,"arts"],[0.99979,-0.02059,130.9,143.5,240.5,274.6,0.0,13.6,"arts"],[0.99979,-0.02059,129.8,143.5,380.1,397.9,0.0,13.8,"arts"],[0.99979,-0.02059,95.8,127.6,394.0,396.5,0.0,13.2,"arts"],[0.99979,-0.02059,61.4,134.5,319.1,376.4,0.0,15.6,"arts"],[0.99979,-0.02059,95.8,127.6,345.5,356.4,0.0,14.2,"arts"],[0.99979,-0.02059,129.8,143.5,319.9,376.4,0.2,15.2,"arts"],[0.99979,-0.02059,136.6,143.5,284.9,342.5,0.2,15.3,"arts"],[0.99979,-0.02059,141.4,143.5,276.6,308.3,0.2,13.7,"arts"],[0.99979,-0.02059,95.7,128.1,233.2,249.4,0.0,13.2,"arts"],[0.99979,-0.02059,116.2,134.5,268.0,316.8,0.0,16.0,"arts"],[0.99979,-0.02059,115.8,119.1,336.3,348.4,0.0,9.8,"arts"],[0.99979,-0.02059,115.8,123.0,302.0,334.4,0.1,14.5,"arts"],[0.99979,-0.02059,173.9,204.1,239.6,270.7,0.0,14.2,"dining"],[0.99979,-0.02059,208.5,216.7,239.6,270.7,0.0,14.2,"dining"],[0.99979,-0.02059,174.9,204.1,278.3,301.1,0.0,13.5,"dining"],[0.99979,-0.02059,208.5,215.7,278.3,301.1,0.0,13.5,"dining"],[-0.02059,-0.99979,-309.2,-291.0,164.8,174.5,0.2,8.6,"dining"],[0.99979,-0.02059,219.9,251.3,328.9,361.2,0.0,11.5,"service"],[0.99979,-0.02059,254.0,275.4,329.2,361.0,0.0,10.9,"service"],[0.99979,-0.02059,253.9,275.5,378.2,391.1,0.0,5.8,"service"],[0.99979,-0.02059,-10.7,3.8,428.3,460.8,0.0,23.3,"home5"],[0.99979,-0.02059,-10.7,3.8,496.9,509.5,0.0,23.3,"home5"],[0.99979,-0.02059,-10.2,3.3,463.2,494.7,0.4,17.7,"home5"],[0.99979,-0.02059,34.9,49.5,426.8,459.4,0.0,23.3,"home5"],[0.99979,-0.02059,34.9,49.5,495.3,521.0,0.0,23.3,"home5"],[0.99979,-0.02059,35.5,49.0,463.1,492.0,0.4,17.7,"home5"],[0.99979,-0.02059,10.9,29.3,424.5,439.5,0.0,8.6,"home5"]];
const ROOF_Y={"main":47.0,"east":37.6,"west":37.6,"arts":17.5,"dining":14.5,"home":23.7,"dorm2":23.7,"home3":23.8,"dorm4":23.8,"home5":23.5,"cafe":11.5,"track":4.5,"courts":4.5};
const SHADOW_FLAGS=[0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,0,0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,0,1,1,0,1,1,1,0,1,1,1,0,0,0,1,1,0,1,0,0,0,1,1,0,0,0,0,0,0,1,0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,1,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,0,1,1,1,1,1,1,1,1,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,0,0,1,1,1,1,1,0,1,0,1,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0];

// Start immediately in Top-Down South-Up bird's-eye pose before FPV fly-in begins!
let yaw=TOP_YAW, pitch=TOP_PITCH, dist=TOP_DIST, targetX=TOP_TX, targetY=TOP_TY, targetZ=TOP_TZ, fpvRoll=0;
let introActive=false, introRaf=0, introStartTs=0, fullPageOpen=false;
let settleAnim=null, settleRaf=0;
let geometry=[], shadowGeometry=[], buildings=[], selected='', dark=false, paused=false, dirtyWhilePaused=false, interacting=false;
let route=[], scheduled=false, ready=false, contextLost=false, idleTimer=null;
let texAtlas=null, texSkybox=null, vpMat=new Float32Array(16);
const pinPool=new Map();

// Stage 3 C4/C5/C6 state
let dayPhase='noon', weather='clear';
let flowEnabled=false, flowDirection='out', flowPaths=[], flowParticles=[];
let evac=null;
let fxRaf=0, fxLastTs=0;
const weatherDrops=Array.from({length:120},(_,i)=>({
 x:((i*73)%1000)/1000,
 y:((i*197)%1000)/1000,
 speed:0.65+((i*37)%100)/120,
 size:1.0+((i*19)%100)/60,
 drift:(((i*53)%100)-50)/160,
}));

function getAtmosphere(){
 // Honor explicit dark mode as night fallback when dayPhase is 'noon' or 'auto'
 const effPhase=(dayPhase==='auto'||!dayPhase)?(dark?'night':'noon'):dayPhase;
 const presets={
  dawn:{sunDir:[-0.84,0.36,-0.38],sunCol:[1.06,0.88,0.76],ambLow:[0.56,0.52,0.54],ambHigh:[0.82,0.74,0.78],skyTop:[0.58,0.62,0.75],skyTint:[0.98,0.84,0.76],fogCol:[0.76,0.74,0.78],shadowCol:[0.30,0.32,0.38],nightGlow:0.18},
  noon:{sunDir:[-0.52,0.78,-0.35],sunCol:[1.03,0.99,0.93],ambLow:[0.58,0.60,0.62],ambHigh:[0.78,0.84,0.91],skyTop:[0.567,0.688,0.790],skyTint:[1.0,1.0,1.0],fogCol:[0.68,0.77,0.85],shadowCol:[0.34,0.41,0.36],nightGlow:0.0},
  dusk:{sunDir:[0.82,0.28,0.44],sunCol:[1.08,0.74,0.50],ambLow:[0.44,0.38,0.42],ambHigh:[0.70,0.56,0.58],skyTop:[0.36,0.38,0.54],skyTint:[0.92,0.68,0.58],fogCol:[0.58,0.50,0.54],shadowCol:[0.22,0.22,0.28],nightGlow:0.42},
  night:{sunDir:[-0.35,0.62,0.55],sunCol:[0.44,0.52,0.72],ambLow:[0.24,0.28,0.36],ambHigh:[0.34,0.42,0.56],skyTop:[0.07,0.11,0.19],skyTint:[0.26,0.34,0.48],fogCol:[0.10,0.15,0.24],shadowCol:[0.08,0.11,0.17],nightGlow:0.88},
 };
 const p=presets[effPhase]||presets.noon;
 const rainOrFog=weather==='rain'||weather==='fog';
 const snowing=weather==='snow';
 const dim=rainOrFog?0.84:(snowing?0.94:1.0);
 const fogMul=weather==='fog'?1.95:(weather==='rain'?1.35:(snowing?1.25:1.0));
 const fogCol=weather==='fog'
  ?(effPhase==='night'?[0.16,0.20,0.27]:[0.78,0.81,0.84])
  :(weather==='snow'?(effPhase==='night'?[0.18,0.22,0.30]:[0.84,0.87,0.90]):p.fogCol);
 return {
  sunDir:p.sunDir,
  sunCol:p.sunCol.map(c=>c*dim),
  ambLow:p.ambLow.map(c=>c*(rainOrFog?0.92:1.0)),
  ambHigh:p.ambHigh.map(c=>c*(rainOrFog?0.90:1.0)),
  skyTop:rainOrFog?p.skyTop.map(c=>c*0.86):p.skyTop,
  skyTint:rainOrFog?p.skyTint.map(c=>c*0.84):p.skyTint,
  fogCol,
  fogMul,
  shadowCol:p.shadowCol,
  nightGlow:p.nightGlow,
 };
}

function rebuildFlowParticles(){
 flowParticles=[];
 if(!Array.isArray(flowPaths)||!flowPaths.length)return;
 for(let pi=0;pi<flowPaths.length;pi++){
  const poly=flowPaths[pi];
  if(!Array.isArray(poly)||poly.length<2)continue;
  let total=0;
  const cum=[0];
  for(let i=1;i<poly.length;i++){
   const a=poly[i-1], b=poly[i];
   total+=Math.hypot(b[0]-a[0],(b[2]??b[1])-(a[2]??a[1]));
   cum.push(total);
  }
  if(total<5)continue;
  const count=Math.max(4,Math.min(12,Math.round(total/48)));
  for(let k=0;k<count;k++){
   flowParticles.push({pi,cum,total,t:(k/count+((pi*0.17)%1))%1,speed:0.055+((k*13+pi*7)%10)*0.004});
  }
 }
}

function samplePolyline(poly,cum,total,t){
 const d=Math.max(0,Math.min(1,t))*total;
 for(let i=1;i<cum.length;i++){
  if(d<=cum[i]||i===cum.length-1){
   const span=Math.max(1e-4,cum[i]-cum[i-1]);
   const u=(d-cum[i-1])/span;
   const a=poly[i-1], b=poly[i];
   const ax=a[0], ay=a.length>=3?a[1]:1.2, az=a.length>=3?a[2]:a[1];
   const bx=b[0], by=b.length>=3?b[1]:1.2, bz=b.length>=3?b[2]:b[1];
   return [ax+(bx-ax)*u, ay+(by-ay)*u+1.3, az+(bz-az)*u];
  }
 }
 return null;
}

function needsFxLoop(){
 return !paused&&!contextLost&&ready&&(flowEnabled||(weather==='rain'||weather==='snow'||weather==='fog'));
}

function drawFxFrame(dtSec){
 if(!fxCanvas||!fxCtx)return;
 const w=canvas.clientWidth||1, h=canvas.clientHeight||1;
 const d=Math.min(devicePixelRatio||1,1.6);
 const tw=Math.max(1,Math.round(w*d)), th=Math.max(1,Math.round(h*d));
 if(fxCanvas.width!==tw||fxCanvas.height!==th){fxCanvas.width=tw;fxCanvas.height=th;}
 fxCtx.setTransform(d,0,0,d,0,0);
 fxCtx.clearRect(0,0,w,h);
 if(!ready||contextLost)return;

 // 1. C4: Luminous monochrome road flow particles strictly on campus roadways (ZERO building tinting)
 if(flowEnabled&&flowParticles.length){
  const reverse=flowDirection==='in';
  const dirSign=reverse?-1:1;
  const effNight=dark||dayPhase==='night'||dayPhase==='dusk';
  fxCtx.save();
  for(let i=0;i<flowParticles.length;i++){
   const p=flowParticles[i];
   p.t=(p.t+dirSign*p.speed*dtSec+1)%1;
   const poly=flowPaths[p.pi];
   const pos=samplePolyline(poly,p.cum,p.total,p.t);
   const tailPos=samplePolyline(poly,p.cum,p.total,(p.t-dirSign*0.025+1)%1);
   if(!pos)continue;
   const sp=project(pos[0],pos[1],pos[2]);
   if(!sp||sp[0]<-20||sp[0]>w+20||sp[1]<-20||sp[1]>h+20)continue;
   const radius=Math.max(2.0,Math.min(5.2,460/Math.max(80,sp[2])));
   if(tailPos){
    const tp=project(tailPos[0],tailPos[1],tailPos[2]);
    if(tp){
     fxCtx.strokeStyle=effNight?'rgba(245,245,247,0.42)':'rgba(20,20,24,0.34)';
     fxCtx.lineWidth=radius*1.05;
     fxCtx.lineCap='round';
     fxCtx.beginPath();fxCtx.moveTo(tp[0],tp[1]);fxCtx.lineTo(sp[0],sp[1]);fxCtx.stroke();
    }
   }
   fxCtx.fillStyle=effNight?'rgba(255,255,255,0.92)':'rgba(20,20,24,0.82)';
   fxCtx.beginPath();fxCtx.arc(sp[0],sp[1],radius,0,Math.PI*2);fxCtx.fill();
   fxCtx.strokeStyle=effNight?'rgba(148,163,184,0.45)':'rgba(255,255,255,0.75)';
   fxCtx.lineWidth=1.1;
   fxCtx.stroke();
  }
  fxCtx.restore();
 }

 // 2. C5: Weather atmospheric particles (rain / snow / fog)
 if(weather==='rain'){
  fxCtx.save();
  fxCtx.strokeStyle=(dark||dayPhase==='night')?'rgba(210,224,242,0.34)':'rgba(70,84,102,0.30)';
  fxCtx.lineWidth=1.15;
  fxCtx.beginPath();
  for(const dr of weatherDrops){
   dr.y=(dr.y+dr.speed*dtSec*1.35)%1;
   dr.x=(dr.x-dtSec*0.12+1)%1;
   const x=dr.x*w, y=dr.y*h;
   fxCtx.moveTo(x,y);
   fxCtx.lineTo(x-5,y+16*dr.size);
  }
  fxCtx.stroke();
  fxCtx.restore();
 }else if(weather==='snow'){
  fxCtx.save();
  fxCtx.fillStyle=(dark||dayPhase==='night')?'rgba(240,245,252,0.72)':'rgba(255,255,255,0.85)';
  for(const dr of weatherDrops){
   dr.y=(dr.y+dr.speed*dtSec*0.22)%1;
   dr.x=(dr.x+(dr.drift+Math.sin(dr.y*12)*0.08)*dtSec+1)%1;
   fxCtx.beginPath();
   fxCtx.arc(dr.x*w,dr.y*h,1.6+dr.size*1.2,0,Math.PI*2);
   fxCtx.fill();
  }
  fxCtx.restore();
 }else if(weather==='fog'){
  fxCtx.save();
  const grad=fxCtx.createLinearGradient(0,0,0,h*0.75);
  const c=(dark||dayPhase==='night')?'28,36,48':'226,232,238';
  grad.addColorStop(0,`rgba(${c},0.28)`);
  grad.addColorStop(0.5,`rgba(${c},0.14)`);
  grad.addColorStop(1,`rgba(${c},0.0)`);
  fxCtx.fillStyle=grad;
  fxCtx.fillRect(0,0,w,h*0.75);
  fxCtx.restore();
 }
}

function syncFxLoop(){
 if(needsFxLoop()){
  if(!fxRaf){
   fxLastTs=performance.now();
   const tick=now=>{
    if(!needsFxLoop()){fxRaf=0;drawFxFrame(0);return;}
    const dt=Math.min(0.06,Math.max(0.008,(now-fxLastTs)/1000));
    fxLastTs=now;
    drawFxFrame(dt);
    fxRaf=requestAnimationFrame(tick);
   };
   fxRaf=requestAnimationFrame(tick);
  }
 }else{
  if(fxRaf){cancelAnimationFrame(fxRaf);fxRaf=0;}
  if(fxCanvas&&fxCtx)fxCtx.clearRect(0,0,fxCanvas.width,fxCanvas.height);
 }
}

function polarToEye(tx,ty,tz,y,p,d){
 const cp=Math.cos(p);
 return [tx+d*cp*Math.sin(y), ty+d*Math.sin(p), tz+d*cp*Math.cos(y)];
}

const INTRO_E0=polarToEye(TOP_TX,TOP_TY,TOP_TZ,TOP_YAW,TOP_PITCH,TOP_DIST);
const INTRO_T0=[TOP_TX,TOP_TY,TOP_TZ];
const INTRO_E3=polarToEye(HERO_TX,HERO_TY,HERO_TZ,HERO_YAW,HERO_PITCH,HERO_DIST);
const INTRO_T3=[HERO_TX,HERO_TY,HERO_TZ];
// Intermediate 3D Cubic Bezier waypoints for authentic FPV swoop from high top-down plan view down across North Plaza to Front Gate & Main Building
const INTRO_E1=[42, 410, -255];
const INTRO_E2=[96, 54, -442];
const INTRO_T1=[2, 6, -70];
const INTRO_T2=[-8, 14, -195];

function cubicBezier3(p0,p1,p2,p3,t){
 const u=1-t, uu=u*u, tt=t*t;
 const w0=uu*u, w1=3*uu*t, w2=3*u*tt, w3=tt*t;
 return [
  w0*p0[0]+w1*p1[0]+w2*p2[0]+w3*p3[0],
  w0*p0[1]+w1*p1[1]+w2*p2[1]+w3*p3[1],
  w0*p0[2]+w1*p1[2]+w2*p2[2]+w3*p3[2],
 ];
}

// Smooth S-curve with brisk FPV dive acceleration and silky cushioned arrival in front of Main Gate & Main Building
function fpvEase(x){
 if(x<=0)return 0; if(x>=1)return 1;
 return x<0.42
  ? 2.75*x*x*(1.08-0.55*x)
  : 1-Math.pow(1-x,3.15)*Math.pow(1-0.42,-1.15)*0.485;
}
// Exact normalized C1 smoothstepquintic: 6t^5 - 15t^4 + 10t^3 blended with easeOutQuart for drone inertia
function droneCurve(t){
 const s=t*t*t*(t*(t*6-15)+10);
 const out=1-Math.pow(1-t,3.4);
 return s*0.62+out*0.38;
}

function stopSettle(){
 if(settleRaf){cancelAnimationFrame(settleRaf);settleRaf=0;}
 settleAnim=null;
}

function startSettle(){
 stopSettle();
 const toDist=Math.max(MIN_DIST,Math.min(MAX_DIST,dist));
 const toPitch=Math.max(MIN_PITCH,Math.min(MAX_PITCH,pitch));
 if(Math.abs(dist-toDist)<0.5&&Math.abs(pitch-toPitch)<0.004){
  clampCamera();
  return;
 }
 settleAnim={fromDist:dist,toDist,fromPitch:pitch,toPitch,startTs:performance.now(),durMs:260};
 const tick=now=>{
  if(!settleAnim||contextLost||introActive){stopSettle();return;}
  const t=Math.min(1,Math.max(0,(now-settleAnim.startTs)/settleAnim.durMs));
  const e=1-Math.pow(1-t,3);
  dist=settleAnim.fromDist+(settleAnim.toDist-settleAnim.fromDist)*e;
  pitch=settleAnim.fromPitch+(settleAnim.toPitch-settleAnim.fromPitch)*e;
  updateVPMatrix();
  render();
  drawLabels();
  if(t>=1){
   stopSettle();
   clampCamera();
   updateVPMatrix();
   render();
   drawLabels();
  }else{
   settleRaf=requestAnimationFrame(tick);
  }
 };
 settleRaf=requestAnimationFrame(tick);
}

function stopIntro(snapToEnd=false){
 if(introRaf){cancelAnimationFrame(introRaf);introRaf=0;}
 if(!introActive&&!snapToEnd)return;
 introActive=false;
 fpvRoll=0;
 const pinsEl=$('pins');
 if(pinsEl)pinsEl.style.opacity='1';
 if(snapToEnd){
  stopSettle();
  yaw=HERO_YAW; pitch=HERO_PITCH; dist=HERO_DIST;
  targetX=HERO_TX; targetY=HERO_TY; targetZ=HERO_TZ;
 }else{
  startSettle();
 }
}

function startIntro(){
 if(!ready||contextLost)return;
 if(introRaf){cancelAnimationFrame(introRaf);introRaf=0;}
 introActive=true;
 yaw=TOP_YAW; pitch=TOP_PITCH; dist=TOP_DIST;
 targetX=TOP_TX; targetY=TOP_TY; targetZ=TOP_TZ;
 fpvRoll=0;
 introStartTs=performance.now();
 const pinsEl=$('pins');
 if(pinsEl)pinsEl.style.opacity='0.92';

 const HOLD_MS=520;
 const FLY_MS=2750;

 const step=now=>{
  if(!introActive||contextLost){introRaf=0;return;}
  if(fullPageOpen){
   // Wait gently if a full-screen page is temporarily covering the scene
   introStartTs=now-HOLD_MS;
   introRaf=requestAnimationFrame(step);
   return;
  }
  const elapsed=Math.max(0,now-introStartTs);
  if(elapsed<=HOLD_MS){
   // Stage 1: Crisp Top-Down South-Up bird's-eye overview on screen
   yaw=TOP_YAW; pitch=TOP_PITCH; dist=TOP_DIST;
   targetX=TOP_TX; targetY=TOP_TY; targetZ=TOP_TZ;
   fpvRoll=0;
   if(pinsEl)pinsEl.style.opacity=String(Math.max(0,0.92*(1-elapsed/HOLD_MS)));
  }else{
   // Stage 2: FPV curving dive & horizon pull-up to Front Gate & Central Main Building
   const rawT=Math.min(1,(elapsed-HOLD_MS)/FLY_MS);
   const u=droneCurve(rawT);
   const eye=cubicBezier3(INTRO_E0,INTRO_E1,INTRO_E2,INTRO_E3,u);
   const tgt=cubicBezier3(INTRO_T0,INTRO_T1,INTRO_T2,INTRO_T3,u);
   targetX=tgt[0]; targetY=tgt[1]; targetZ=tgt[2];
   const dx=eye[0]-tgt[0], dy=eye[1]-tgt[1], dz=eye[2]-tgt[2];
   const d=Math.hypot(dx,dy,dz)||1;
   dist=d;
   pitch=Math.asin(Math.max(-0.99,Math.min(0.999,dy/d)));
   yaw=Math.atan2(dx,dz);
   // Subtle authentic FPV banking roll into the northward swoop, decaying smoothly to 0°
   const bankWave=Math.sin(rawT*Math.PI);
   fpvRoll=-0.068*bankWave*bankWave*(1-rawT*0.35);

   if(pinsEl){
    pinsEl.style.opacity=rawT<0.70?'0':String(((rawT-0.70)/0.30).toFixed(3));
   }

   if(rawT>=1){
    stopIntro(true);
    updateVPMatrix();
    render();
    drawLabels();
    return;
   }
  }
  updateVPMatrix();
  render();
  drawLabels();
  introRaf=requestAnimationFrame(step);
 };

 introRaf=requestAnimationFrame(step);
}

// opaque origin（null）时无法限定接收方，宁可不发也不广播给任意父页面
const safeTargetOrigin=(window.location.origin&&window.location.origin!=='null')?window.location.origin:null;
const notify=(kind,data={})=>{
 if(window.CampusBridge&&window.CampusBridge.postMessage){
  window.CampusBridge.postMessage(JSON.stringify({kind,...data}));
 }else if(parent&&parent!==window&&safeTargetOrigin){
  parent.postMessage(JSON.stringify({kind,...data}),safeTargetOrigin);
 }
};
const BUILDING_IDS=new Set(['main','east','west','home','dorm2','home3','dorm4','home5','arts','dining','cafe']);
const isActualBuilding=b=>BUILDING_IDS.has(b.id)||(b.kind!=='运动'&&b.kind!=='交通'&&b.id!=='bridge');

function markInteracting(){
 if(introActive)stopIntro(false);
 if(settleAnim)stopSettle();
 interacting=true;
 if(idleTimer)clearTimeout(idleTimer);
 idleTimer=setTimeout(()=>{
  interacting=false;
  if(!paused)update(true);
 },120);
}

function clampCamera(){
 if(introActive||settleAnim)return;
 dist=Math.max(MIN_DIST,Math.min(MAX_DIST,dist));
 pitch=Math.max(MIN_PITCH,Math.min(MAX_PITCH,pitch));
 const dx=targetX-SKY_CX, dz=targetZ-60;
 const r=Math.hypot(dx,dz), maxTargetR=410;
 if(r>maxTargetR){targetX=SKY_CX+dx*(maxTargetR/r);targetZ=60+dz*(maxTargetR/r);}
 const cp=Math.cos(pitch);
 const ex=targetX+dist*cp*Math.sin(yaw), ez=targetZ+dist*cp*Math.cos(yaw);
 const er=Math.hypot(ex-SKY_CX,ez-SKY_CZ), maxEyeR=850;
 if(er>maxEyeR){
  const pull=(er-maxEyeR);
  const ux=(ex-SKY_CX)/er, uz=(ez-SKY_CZ)/er;
  targetX-=ux*pull; targetZ-=uz*pull;
 }
}

function getEye(){
 const cp=Math.cos(pitch);
 return [
  targetX+dist*cp*Math.sin(yaw),
  targetY+dist*Math.sin(pitch),
  targetZ+dist*cp*Math.cos(yaw),
 ];
}

function updateVPMatrix(){
 clampCamera();
 const [ex,ey,ez]=getEye();
 let fx=targetX-ex, fy=targetY-ey, fz=targetZ-ez;
 const fl=Math.hypot(fx,fy,fz)||1; fx/=fl; fy/=fl; fz/=fl;
 let sx=-fz, sy=0, sz=fx;
 const sl=Math.hypot(sx,sz)||1; sx/=sl; sz/=sl;
 let ux=-sz*fy, uy=sz*fx-sx*fz, uz=sx*fy;
 if(Math.abs(fpvRoll)>1e-5){
  const cr=Math.cos(fpvRoll), sr=Math.sin(fpvRoll);
  const rsx=cr*sx+sr*ux, rsy=cr*sy+sr*uy, rsz=cr*sz+sr*uz;
  const rux=-sr*sx+cr*ux, ruy=-sr*sy+cr*uy, ruz=-sr*sz+cr*uz;
  sx=rsx; sy=rsy; sz=rsz;
  ux=rux; uy=ruy; uz=ruz;
 }
 const view=[
  sx, ux, -fx, 0,
  sy, uy, -fy, 0,
  sz, uz, -fz, 0,
  -(sx*ex+sy*ey+sz*ez), -(ux*ex+uy*ey+uz*ez), (fx*ex+fy*ey+fz*ez), 1,
 ];
 const aspect=Math.max(0.2,(canvas.clientWidth||1)/(canvas.clientHeight||1));
 const f=1/Math.tan(FOV_Y/2), near=2.0, far=4500.0, nf=1/(near-far);
 const proj=[
  f/aspect, 0, 0, 0,
  0, f, 0, 0,
  0, 0, (far+near)*nf, -1,
  0, 0, (2*far*near)*nf, 0,
 ];
 for(let col=0;col<4;col++){
  for(let row=0;row<4;row++){
   vpMat[col*4+row]=
    proj[0*4+row]*view[col*4+0]+
    proj[1*4+row]*view[col*4+1]+
    proj[2*4+row]*view[col*4+2]+
    proj[3*4+row]*view[col*4+3];
  }
 }
}

function project(x,y,z){
 const m=vpMat;
 const cx=m[0]*x+m[4]*y+m[8]*z+m[12];
 const cy=m[1]*x+m[5]*y+m[9]*z+m[13];
 const cw=m[3]*x+m[7]*y+m[11]*z+m[15];
 if(cw<=0.5)return null;
 return [(cx/cw*0.5+0.5)*canvas.clientWidth, (0.5-cy/cw*0.5)*canvas.clientHeight, cw];
}

function rayHitsOtherBuilding(ex,ey,ez,tx,ty,tz,skipBid){
 const dx=tx-ex, dy=ty-ey, dz=tz-ez;
 const invY=Math.abs(dy)>1e-6?1/dy:1e9;
 for(let i=0;i<OBBS.length;i++){
  const o=OBBS[i], obid=o[8];
  if(obid===skipBid)continue;
  if((skipBid==='main'||skipBid==='east'||skipBid==='west')&&obid==='wings')continue;
  const ux=o[0], uz=o[1];
  const eu=ex*ux+ez*uz, ev=-ex*uz+ez*ux;
  const du=dx*ux+dz*uz, dv=-dx*uz+dz*ux;
  const invU=Math.abs(du)>1e-6?1/du:1e9;
  const invV=Math.abs(dv)>1e-6?1/dv:1e9;
  let t1=(o[2]-eu)*invU, t2=(o[3]-eu)*invU;
  let tmin=Math.min(t1,t2), tmax=Math.max(t1,t2);
  t1=(o[4]-ev)*invV; t2=(o[5]-ev)*invV;
  tmin=Math.max(tmin,Math.min(t1,t2)); tmax=Math.min(tmax,Math.max(t1,t2));
  if(tmax<tmin)continue;
  t1=(o[6]-ey)*invY; t2=(o[7]-ey)*invY;
  tmin=Math.max(tmin,Math.min(t1,t2)); tmax=Math.min(tmax,Math.max(t1,t2));
  if(tmax>=Math.max(0.01,tmin)&&tmin<0.98)return true;
 }
 return false;
}

function buildingRoofY(b){
 return ROOF_Y[b.id]||(b.kind==='教学'?32:18);
}

function isBuildingOccluded(b,ex,ey,ez){
 if(b.id===selected)return false;
 const ry=buildingRoofY(b);
 if(!rayHitsOtherBuilding(ex,ey,ez,b.x,ry+3.0,b.z,b.id))return false;
 if(!rayHitsOtherBuilding(ex,ey,ez,b.x,Math.max(2.5,ry-0.8),b.z,b.id))return false;
 const fx=b.x-ex, fz=b.z-ez, fl=Math.hypot(fx,fz)||1;
 const rx=-fz/fl, rz=fx/fl;
 return rayHitsOtherBuilding(ex,ey,ez,b.x-rx*6,Math.max(2.5,ry*0.75),b.z-rz*6,b.id)
  && rayHitsOtherBuilding(ex,ey,ez,b.x+rx*6,Math.max(2.5,ry*0.75),b.z+rz*6,b.id);
}

const svg=(type,attrs)=>{const e=document.createElementNS('http://www.w3.org/2000/svg',type);Object.entries(attrs).forEach(([k,v])=>e.setAttribute(k,v));return e};

function ensurePinElement(b){
 let rec=pinPool.get(b.id);
 if(rec)return rec;
 const btn=document.createElement('button');
 btn.type='button';
 const dot=document.createElement('span'); dot.className='dot';
 const title=document.createElement('span');
 btn.append(dot,title);
 btn.addEventListener('click',()=>{
  const cur=buildings.find(v=>v.id===b.id)||b;
  pick(cur);
 });
 $('pins').append(btn);
 rec={btn,title,cls:'',titleTxt:'',tx:-9999,ty:-9999,hidden:true};
 pinPool.set(b.id,rec);
 return rec;
}

function drawLabels(){
 const overlay=$('overlay'); overlay.replaceChildren();
 const [ex,ey,ez]=getEye();
 const used=[];
 const shownIds=new Set();
 const candidates=[];

 for(const b of buildings){
  // Strictly mark actual campus buildings only (never bridges or open-air fields unless explicitly selected)
  if(!isActualBuilding(b)&&b.id!==selected)continue;
  const labelY=buildingRoofY(b)+3.5;
  const p=project(b.x,labelY,b.z);
  if(!p)continue;
  const [x,y,w]=p;
  if(x<-60||x>canvas.clientWidth+60||y<-40||y>canvas.clientHeight+40)continue;
  // At low horizon angles (e.g. facing North Gate), avoid cluttering distant 600m+ background buildings near the horizon
  if(b.id!==selected&&pitch<0.40&&w>520)continue;
  if(isBuildingOccluded(b,ex,ey,ez))continue;
  candidates.push({b,x,y,w});
 }

 // Sort selected first, then front-to-back by camera depth so foreground buildings always take label priority
 candidates.sort((a,c)=>{
  const selDiff=Number(c.b.id===selected)-Number(a.b.id===selected);
  return selDiff!==0?selDiff:(a.w-c.w);
 });

 for(const {b,x,y} of candidates){
  if(b.id!==selected&&used.some(q=>Math.abs(q[0]-x)<82&&Math.abs(q[1]-y)<35))continue;
  used.push([x,y]);
  shownIds.add(b.id);

  const rec=ensurePinElement(b);
  const nextCls='pin'+(b.id===selected?' sel':'');
  const nextTitle=b.name;
  if(rec.hidden){rec.btn.hidden=false;rec.hidden=false;}
  if(rec.cls!==nextCls){rec.btn.className=nextCls;rec.cls=nextCls;}
  if(rec.titleTxt!==nextTitle){rec.title.textContent=nextTitle;rec.titleTxt=nextTitle;}
  const rx=Math.round(x*2)/2, ry=Math.round(y*2)/2;
  if(rec.tx!==rx||rec.ty!==ry){
   rec.tx=rx; rec.ty=ry;
   rec.btn.style.transform=`translate3d(${rx}px,${ry}px,0) translate(-50%,-100%)`;
  }
 }

 for(const [id,rec] of pinPool.entries()){
  if(!shownIds.has(id)&&!rec.hidden){
   rec.btn.hidden=true;
   rec.hidden=true;
  }
 }

 if(route.length){
  const pts=route.map(r=>r.length>=3?project(r[0],r[1]+0.9,r[2]):project(r[0],2.2,r[1])).filter(Boolean);
  if(pts.length>1){
   const dStr=pts.map(p=>p[0].toFixed(1)+','+p[1].toFixed(1)).join(' ');
   const mainStroke=dark?'#f5f5f7':'#1d1d1f';
   const dashStroke=dark?'#18181b':'#ffffff';
   const glowStroke=dark?'rgba(255,255,255,0.28)':'rgba(0,0,0,0.22)';
   overlay.append(svg('polyline',{points:dStr,stroke:glowStroke,'stroke-width':12,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
   overlay.append(svg('polyline',{points:dStr,stroke:mainStroke,'stroke-width':6,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
   overlay.append(svg('polyline',{points:dStr,stroke:dashStroke,'stroke-width':2.4,'stroke-dasharray':'8 6','stroke-linecap':'round','stroke-linejoin':'round',fill:'none',class:'nav-dash'}));
   const s=pts[0], e=pts[pts.length-1];
   overlay.append(svg('circle',{cx:s[0],cy:s[1],r:11,fill:'#16a34a',stroke:'#fff','stroke-width':2.5}));
   const st=svg('text',{x:s[0],y:s[1],class:'nav-marker'});st.textContent='起';overlay.append(st);
   overlay.append(svg('circle',{cx:e[0],cy:e[1],r:11,fill:'#dc2626',stroke:'#fff','stroke-width':2.5}));
   const et=svg('text',{x:e[0],y:e[1],class:'nav-marker'});et.textContent='终';overlay.append(et);
  }
 }

 // C6: Emergency evacuation drill corridors, 3D-projected hazard perimeter ring & safe assembly beacon (ZERO building tinting)
 if(evac&&evac.active){
  if(Array.isArray(evac.incident)&&evac.incident.length>=2){
   const ix=evac.incident[0], iz=evac.incident[1], rad=Math.max(15,Number(evac.radius)||60);
   const ringPts=[];
   for(let k=0;k<=28;k++){
    const a=(k/28)*Math.PI*2;
    const pr=project(ix+Math.cos(a)*rad,1.4,iz+Math.sin(a)*rad);
    if(pr)ringPts.push(pr[0].toFixed(1)+','+pr[1].toFixed(1));
   }
   if(ringPts.length>6){
    overlay.append(svg('polygon',{points:ringPts.join(' '),fill:'rgba(220,38,38,0.12)',stroke:'#dc2626','stroke-width':2.2,'stroke-dasharray':'8 6'}));
   }
  }
  if(Array.isArray(evac.routes)){
   for(const er of evac.routes){
    const pts=er.map(r=>r.length>=3?project(r[0],r[1]+1.0,r[2]):project(r[0],2.2,r[1])).filter(Boolean);
    if(pts.length>1){
     const dStr=pts.map(p=>p[0].toFixed(1)+','+p[1].toFixed(1)).join(' ');
     overlay.append(svg('polyline',{points:dStr,stroke:'rgba(245,158,11,0.34)','stroke-width':12,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
     overlay.append(svg('polyline',{points:dStr,stroke:'#d97706','stroke-width':5.5,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
     overlay.append(svg('polyline',{points:dStr,stroke:'#ffffff','stroke-width':2.3,'stroke-dasharray':'10 6','stroke-linecap':'round','stroke-linejoin':'round',fill:'none',class:'evac-dash'}));
    }
   }
  }
  if(Array.isArray(evac.incident)&&evac.incident.length>=2){
   const ip=project(evac.incident[0],18,evac.incident[1]);
   if(ip){
    overlay.append(svg('circle',{cx:ip[0],cy:ip[1],r:13,fill:'#dc2626',stroke:'#fff','stroke-width':2.5}));
    const it=svg('text',{x:ip[0],y:ip[1],class:'nav-marker'});it.textContent='险';overlay.append(it);
   }
  }
  if(Array.isArray(evac.assembly)&&evac.assembly.length>=2){
   const ap=project(evac.assembly[0],5,evac.assembly[1]);
   if(ap){
    overlay.append(svg('circle',{cx:ap[0],cy:ap[1],r:13,fill:'#16a34a',stroke:'#fff','stroke-width':2.5}));
    const at=svg('text',{x:ap[0],y:ap[1],class:'nav-marker'});at.textContent='安';overlay.append(at);
   }
  }
 }
}

function pick(b){if(introActive)stopIntro(false);selected=b.id;notify('select',{id:b.id});update(true);}
function update(force=false){
 if(contextLost||introActive)return;
 if(paused&&!force)return;
 if(!scheduled){
  scheduled=true;
  requestAnimationFrame(()=>{
   scheduled=false;
   if(contextLost||introActive||(paused&&!force))return;
   updateVPMatrix();
   render();
   drawLabels();
  });
 }
}

const vert=`#version 300 es
layout(location=0) in vec3 p;
layout(location=1) in vec2 uv;
layout(location=2) in vec4 matNorm;
layout(location=3) in mat4 model;
uniform mat4 uVP;
uniform vec3 uEye;
uniform int pass;
uniform vec3 uSunDir;
uniform vec3 uSunCol;
uniform vec3 uAmbLow;
uniform vec3 uAmbHigh;
uniform float uFogMul;
out vec3 world;
out vec2 tex;
out vec3 vLight;
out float vFog;
flat out int material;
void main(){
 world=(model*vec4(p,1.0)).xyz;
 vec3 w=world;
 if(pass==1){w.x+=w.y*0.36;w.z+=w.y*0.24;w.y=0.05;}
 gl_Position=uVP*vec4(w,1.0);
 tex=uv;
 material=int(matNorm.x+0.5);
 if(pass==1){vLight=vec3(1.0);vFog=0.0;return;}
 vec3 decoded=(matNorm.yzw-128.0)/127.0;
 vec3 rawN=mat3(model)*decoded;
 float nLen=length(rawN);
 vec3 n=nLen>0.05?(rawN/nLen):vec3(0.0,1.0,0.0);
 vec3 sunDir=normalize(uSunDir);
 float ndl=max(dot(n,sunDir),0.0);
 float backFill=max(dot(n,-sunDir),0.0)*0.12;
 float hemi=n.y*0.5+0.5;
 vec3 skyAmbient=mix(uAmbLow,uAmbHigh,hemi);
 vec3 sunColor=uSunCol*(ndl*0.48+backFill);
 vLight=skyAmbient*0.74+sunColor;
 float camDist=length(w.xz-uEye.xz);
 vFog=clamp(((camDist-680.0)/920.0)*uFogMul,0.0,0.68);
}`;

const frag=`#version 300 es
precision highp float;
precision highp int;
in vec3 world;
in vec2 tex;
in vec3 vLight;
in float vFog;
flat in int material;
uniform sampler2D atlas;
uniform sampler2D skybox;
uniform int pass;
uniform vec3 uSkyTop;
uniform vec3 uSkyTint;
uniform vec3 uFogCol;
uniform vec3 uShadowCol;
uniform float uNightGlow;
out vec4 color;
void main(){
 if(pass==1){
  if(world.y<1.6)discard;
  color=vec4(uShadowCol,1.0);
  return;
 }
 if(material==10){
  float v=clamp(tex.y,0.004,0.996);
  vec3 sky=texture(skybox,vec2(fract(tex.x),v)).rgb*uSkyTint;
  float topBlend=smoothstep(0.005,0.11,v);
  color=vec4(mix(uSkyTop,sky,topBlend),1.0);
  return;
 }
 if(material==9 && length(world.xz-vec2(0.0,140.0))>982.0)discard;
 vec2 cell=vec2(float(material%8),float(material/8));
 vec3 albedo=texture(atlas,(cell+0.006+0.988*fract(tex))/vec2(8.0,14.0)).rgb;
 if(material>=20&&material<=24)albedo=material==20?vec3(0.42,0.36,0.29):vec3(0.34,0.52,0.31);
 if(material==79||material==85)albedo=vec3(0.36,0.63,0.70);
 vec3 lit=albedo*vLight;
 // Subtle warm interior window glow at dusk/night on vertical architectural glass surfaces (NEVER recolors building roofs/hulls)
 if(uNightGlow>0.05 && world.y>3.2 && material!=9 && material!=10 && !(material>=20&&material<=24) && material!=79 && material!=85){
  float lum=dot(albedo,vec3(0.299,0.587,0.114));
  float glassMask=smoothstep(0.44,0.20,lum);
  vec2 wGrid=fract(vec2((world.x+world.z)*0.24,world.y*0.30));
  float pane=step(0.18,wGrid.x)*step(wGrid.x,0.82)*step(0.22,wGrid.y)*step(wGrid.y,0.78);
  float seed=fract(sin(dot(floor(vec2((world.x+world.z)*0.24,world.y*0.30)),vec2(12.9898,78.233)))*43758.5453);
  float litWin=step(0.42,seed)*pane*glassMask*uNightGlow;
  lit+=vec3(1.0,0.84,0.58)*(litWin*0.52);
 }
 color=vec4(mix(lit,uFogCol,vFog),1.0);
}`;

let prog,uVP,uEye,uPass,uSunDir,uSunCol,uAmbLow,uAmbHigh,uFogMul,uSkyTop,uSkyTint,uFogCol,uShadowCol,uNightGlow;
function shader(type,src){const obj=gl.createShader(type);gl.shaderSource(obj,src);gl.compileShader(obj);if(!gl.getShaderParameter(obj,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(obj));return obj;}
function buffer(target,data){const b=gl.createBuffer();gl.bindBuffer(target,b);gl.bufferData(target,data,gl.STATIC_DRAW);return b;}
function mesh(vb,offset,ib,indexOffset,count,instances){
 const vao=gl.createVertexArray();gl.bindVertexArray(vao);
 gl.bindBuffer(gl.ARRAY_BUFFER,vb);
 gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,24,offset);
 gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,2,gl.FLOAT,false,24,offset+12);
 gl.enableVertexAttribArray(2);gl.vertexAttribPointer(2,4,gl.UNSIGNED_BYTE,false,24,offset+20);
 gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,ib);
 buffer(gl.ARRAY_BUFFER,new Float32Array(instances.flat()));
 for(let i=0;i<4;i++){
  gl.enableVertexAttribArray(3+i);
  gl.vertexAttribPointer(3+i,4,gl.FLOAT,false,64,16*i);
  gl.vertexAttribDivisor(3+i,1);
 }
 return {vao,indexOffset,count,n:instances.length};
}
function draw(m){gl.bindVertexArray(m.vao);gl.drawElementsInstanced(gl.TRIANGLES,m.count,gl.UNSIGNED_INT,m.indexOffset,m.n);}

function render(){
 if(!ready||contextLost)return;
 const maxDpr=(interacting||introActive)?1.45:2.0;
 const d=Math.min(devicePixelRatio||1,maxDpr), w=canvas.clientWidth, h=canvas.clientHeight;
 const tw=Math.max(1,Math.round(w*d)), th=Math.max(1,Math.round(h*d));
 if(canvas.width!==tw||canvas.height!==th){canvas.width=tw;canvas.height=th;}
 gl.viewport(0,0,canvas.width,canvas.height);
 const atm=getAtmosphere();
 gl.clearColor(atm.skyTop[0],atm.skyTop[1],atm.skyTop[2],1.0);
 gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
 gl.activeTexture(gl.TEXTURE0);gl.bindTexture(gl.TEXTURE_2D,texAtlas);
 gl.activeTexture(gl.TEXTURE1);gl.bindTexture(gl.TEXTURE_2D,texSkybox);
 const [ex,ey,ez]=getEye();
 gl.uniformMatrix4fv(uVP,false,vpMat);
 gl.uniform3f(uEye,ex,ey,ez);
 gl.uniform3fv(uSunDir,atm.sunDir);
 gl.uniform3fv(uSunCol,atm.sunCol);
 gl.uniform3fv(uAmbLow,atm.ambLow);
 gl.uniform3fv(uAmbHigh,atm.ambHigh);
 gl.uniform1f(uFogMul,atm.fogMul);
 gl.uniform3fv(uSkyTop,atm.skyTop);
 gl.uniform3fv(uSkyTint,atm.skyTint);
 gl.uniform3fv(uFogCol,atm.fogCol);
 gl.uniform3fv(uShadowCol,atm.shadowCol);
 gl.uniform1f(uNightGlow,atm.nightGlow);
 gl.uniform1i(uPass,1);
 for(let i=0;i<shadowGeometry.length;i++)draw(shadowGeometry[i]);
 gl.uniform1i(uPass,0);
 for(let i=0;i<geometry.length;i++)draw(geometry[i]);
}

async function decompressGzip(resp){
 if(!resp.ok)throw Error('HTTP_'+resp.status);
 const buf=await resp.arrayBuffer();
 const head=new Uint8Array(buf,0,Math.min(2,buf.byteLength));
 if(head.length===2&&head[0]===0x1f&&head[1]===0x8b&&typeof DecompressionStream!=='undefined'){
  return await new Response(new Blob([buf]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
 }
 return buf;
}

async function fetchChecked(url){
 const r=await fetch(url);
 if(!r.ok)throw Error('HTTP_'+r.status);
 return r;
}

async function init(skipIntro=false){
 if(!gl){
  const err=Error('NO_WEBGL2'); err.code='NO_WEBGL2'; throw err;
 }
 prog=gl.createProgram();
 gl.attachShader(prog,shader(gl.VERTEX_SHADER,vert));
 gl.attachShader(prog,shader(gl.FRAGMENT_SHADER,frag));
 gl.linkProgram(prog);
 if(!gl.getProgramParameter(prog,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(prog));
 gl.useProgram(prog);
 uVP=gl.getUniformLocation(prog,'uVP');
 uEye=gl.getUniformLocation(prog,'uEye');
 uPass=gl.getUniformLocation(prog,'pass');
 uSunDir=gl.getUniformLocation(prog,'uSunDir');
 uSunCol=gl.getUniformLocation(prog,'uSunCol');
 uAmbLow=gl.getUniformLocation(prog,'uAmbLow');
 uAmbHigh=gl.getUniformLocation(prog,'uAmbHigh');
 uFogMul=gl.getUniformLocation(prog,'uFogMul');
 uSkyTop=gl.getUniformLocation(prog,'uSkyTop');
 uSkyTint=gl.getUniformLocation(prog,'uSkyTint');
 uFogCol=gl.getUniformLocation(prog,'uFogCol');
 uShadowCol=gl.getUniformLocation(prog,'uShadowCol');
 uNightGlow=gl.getUniformLocation(prog,'uNightGlow');

 const asset='scene-assets/';
 const [manifest,bin,atlasImg,skyImg]=await Promise.all([
  fetchChecked(asset+'scene.json'+ASSET_VER).then(r=>r.json()),
  fetch(asset+'campus.bin.gz'+ASSET_VER).then(decompressGzip),
  createImageBitmap(await (await fetchChecked(asset+'materials.jpg'+ASSET_VER)).blob()),
  createImageBitmap(await (await fetchChecked(asset+'skybox.jpg'+ASSET_VER)).blob()),
 ]);

 texAtlas=gl.createTexture();
 gl.activeTexture(gl.TEXTURE0);
 gl.bindTexture(gl.TEXTURE_2D,texAtlas);
 gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,atlasImg);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
 gl.uniform1i(gl.getUniformLocation(prog,'atlas'),0);

 texSkybox=gl.createTexture();
 gl.activeTexture(gl.TEXTURE1);
 gl.bindTexture(gl.TEXTURE_2D,texSkybox);
 gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,skyImg);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.REPEAT);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
 gl.uniform1i(gl.getUniformLocation(prog,'skybox'),1);

 const vb=buffer(gl.ARRAY_BUFFER,bin),ib=buffer(gl.ELEMENT_ARRAY_BUFFER,bin);
 geometry=manifest.map(([o,v,i,n,ms])=>mesh(vb,o,ib,i,n,ms));
 shadowGeometry=geometry.filter((_,idx)=>SHADOW_FLAGS[idx]===1);
 gl.enable(gl.DEPTH_TEST);gl.depthFunc(gl.LEQUAL);
 ready=true;$('err').hidden=true;
 if(skipIntro){
  clampCamera();
  updateVPMatrix();
  render();
  drawLabels();
 }else{
  // Launch Top-Down South-Up overview -> FPV curving swoop to Front Gate & Central Main Building!
  startIntro();
 }
 syncFxLoop();
}

canvas.addEventListener('webglcontextlost',e=>{
 e.preventDefault();
 stopIntro(true);
 stopSettle();
 contextLost=true; ready=false;
 $('err').hidden=false;
 $('err').textContent='三维渲染上下文暂时挂起，正在恢复…';
});
canvas.addEventListener('webglcontextrestored',()=>{
 contextLost=false;
 init(true).catch(handleInitError);
});

const changeZoom=factor=>{markInteracting();dist=Math.max(MIN_DIST,Math.min(MAX_DIST,dist/factor));update(true);};
const pan=(dxPx,dyPx)=>{
 const h=Math.max(1,canvas.clientHeight);
 const metersPerPx=(2*dist*Math.tan(FOV_Y/2))/h;
 const rx=Math.cos(yaw), rz=-Math.sin(yaw);
 const fx=-Math.sin(yaw), fz=-Math.cos(yaw);
 const mx=-dxPx*metersPerPx;
 const mz=(dyPx*metersPerPx)/Math.max(0.32,Math.sin(pitch));
 targetX+=rx*mx+fx*mz;
 targetZ+=rz*mx+fz*mz;
 clampCamera();
};

const pointers=new Map();
let mouseDrag=null, pinchState=null, tapCandidate=null;

function pickClosestUnoccludedBuilding(clientX,clientY,maxPx){
 const [ex,ey,ez]=getEye();
 const pt=buildings.map(b=>{
  if(!isActualBuilding(b))return null;
  if(isBuildingOccluded(b,ex,ey,ez))return null;
  const p=project(b.x,12,b.z);
  return p?[Math.hypot(p[0]-clientX,p[1]-clientY),b]:null;
 }).filter(Boolean).sort((a,b)=>a[0]-b[0])[0];
 if(pt&&pt[0]<maxPx)pick(pt[1]);
}

canvas.oncontextmenu=e=>e.preventDefault();
canvas.onpointerdown=e=>{
 if(introActive)stopIntro(false);
 paused=false;document.body.classList.remove('paused');
 try{canvas.setPointerCapture(e.pointerId);}catch(_){}
 if(e.pointerType==='touch'){
  pointers.set(e.pointerId,{x:e.clientX,y:e.clientY});
  if(pointers.size===1){
   tapCandidate={id:e.pointerId,x:e.clientX,y:e.clientY,moved:false};
   pinchState=null;
  }else if(pointers.size===2){
   tapCandidate=null;
   const [a,b]=[...pointers.values()];
   pinchState={
    dist:Math.hypot(b.x-a.x,b.y-a.y),
    ang:Math.atan2(b.y-a.y,b.x-a.x),
    mx:(a.x+b.x)/2, my:(a.y+b.y)/2,
   };
  }
 }else{
  const rotateMode=(e.button===2)||(e.button===0&&e.shiftKey);
  mouseDrag={x:e.clientX,y:e.clientY,sx:e.clientX,sy:e.clientY,rotate:rotateMode};
 }
};

canvas.onpointermove=e=>{
 if(e.pointerType==='touch'){
  if(!pointers.has(e.pointerId))return;
  const prev=pointers.get(e.pointerId);
  const dx=e.clientX-prev.x, dy=e.clientY-prev.y;
  pointers.set(e.pointerId,{x:e.clientX,y:e.clientY});
  if(pointers.size===1){
   if(tapCandidate&&Math.hypot(e.clientX-tapCandidate.x,e.clientY-tapCandidate.y)>=6)tapCandidate.moved=true;
   markInteracting();pan(dx,dy);update(true);
  }else if(pointers.size===2){
   const [a,b]=[...pointers.values()];
   const pDist=Math.hypot(b.x-a.x,b.y-a.y);
   const ang=Math.atan2(b.y-a.y,b.x-a.x);
   const mx=(a.x+b.x)/2, my=(a.y+b.y)/2;
   if(pinchState&&pinchState.dist>10){
    markInteracting();
    const factor=pDist/pinchState.dist;
    dist=Math.max(MIN_DIST,Math.min(MAX_DIST,dist/factor));
    let dAng=ang-pinchState.ang;
    if(dAng>Math.PI)dAng-=2*Math.PI;
    if(dAng<-Math.PI)dAng+=2*Math.PI;
    yaw-=dAng;
    pitch=Math.max(MIN_PITCH,Math.min(MAX_PITCH,pitch+(my-pinchState.my)*0.003));
   }
   pinchState={dist:pDist,ang,mx,my};
   update(true);
  }
 }else if(mouseDrag){
  const dx=e.clientX-mouseDrag.x, dy=e.clientY-mouseDrag.y;
  markInteracting();
  if(mouseDrag.rotate){
   yaw-=dx*0.005;
   pitch=Math.max(MIN_PITCH,Math.min(MAX_PITCH,pitch+dy*0.004));
  }else{
   pan(dx,dy);
  }
  mouseDrag.x=e.clientX; mouseDrag.y=e.clientY;
  update(true);
 }
};

function handlePointerEnd(e){
 if(e.pointerType==='touch'){
  pointers.delete(e.pointerId);
  if(pointers.size<2)pinchState=null;
  if(tapCandidate&&tapCandidate.id===e.pointerId&&!tapCandidate.moved){
   pickClosestUnoccludedBuilding(e.clientX,e.clientY,42);
  }
  if(pointers.size===0)tapCandidate=null;
 }else if(mouseDrag){
  if(!mouseDrag.rotate&&Math.hypot(e.clientX-mouseDrag.sx,e.clientY-mouseDrag.sy)<6){
   pickClosestUnoccludedBuilding(e.clientX,e.clientY,36);
  }
  mouseDrag=null;
 }
}
canvas.onpointerup=handlePointerEnd;
canvas.onpointercancel=handlePointerEnd;

canvas.onwheel=e=>{if(introActive)stopIntro(false);paused=false;document.body.classList.remove('paused');e.preventDefault();changeZoom(Math.exp(-e.deltaY*0.0015));};
canvas.onkeydown=e=>{
 const delta={ArrowDown:[0,-30],ArrowUp:[0,30],ArrowLeft:[30,0],ArrowRight:[-30,0]}[e.key];
 if(delta){e.preventDefault();markInteracting();pan(...delta);update(true);}
 else if(e.key==='['){markInteracting();yaw+=0.12;update(true);}
 else if(e.key===']'){markInteracting();yaw-=0.12;update(true);}
};

 let lastBldSignature='', lastFlowPathCount=-1, lastEvacSig='';
window.receiveCampusConfig=function(raw){
 const d=typeof raw==='string'?JSON.parse(raw):raw;
 const wasPaused=paused;
 if(typeof d.fullPageOpen==='boolean')fullPageOpen=d.fullPageOpen;
 if(typeof d.paused==='boolean'){
  paused=d.paused;
  document.body.classList.toggle('paused',paused);
  syncFxLoop();
  if(paused&&d.onlyPause)return;
 }
 if(!Array.isArray(d.buildings)){
  if(wasPaused&&!paused&&dirtyWhilePaused){
   dirtyWhilePaused=false;
   update(true);
  }
  syncFxLoop();
  return;
 }
 const prevDark=dark, prevSel=selected, prevDay=dayPhase, prevWeather=weather;
 const prevRouteLen=route.length;
 const nextBldSig=d.buildings.map(b=>(b.id||'')+':'+(b.name||'')).join('|');
 const bldChanged=nextBldSig!==lastBldSignature;
 lastBldSignature=nextBldSig;

 buildings=d.buildings;selected=d.selected;route=d.route||[];
 dark=!!d.dark;
 document.body.classList.toggle('dark',dark);

 // C5 daylight & weather
 dayPhase=typeof d.dayPhase==='string'?d.dayPhase:'auto';
 weather=typeof d.weather==='string'?d.weather:'clear';

 // C4 road flow particles
 flowEnabled=!!d.flowEnabled;
 flowDirection=d.flowDirection==='in'?'in':'out';
 if(Array.isArray(d.flowPaths)&&d.flowPaths.length!==lastFlowPathCount){
  flowPaths=d.flowPaths;
  lastFlowPathCount=d.flowPaths.length;
  rebuildFlowParticles();
 }

 // C6 evacuation overlay
 evac=d.evac&&d.evac.active?d.evac:null;
 const nextEvacSig=evac?JSON.stringify([evac.incident,evac.radius,evac.assembly,(evac.routes||[]).length]):'';
 const evacChanged=nextEvacSig!==lastEvacSig;
 lastEvacSig=nextEvacSig;

 let cameraChanged=false;
 if(d.focus&&d.focus!==window.lastFocus){
  window.lastFocus=d.focus;
  if(introActive)stopIntro(false);
  const b=buildings.find(v=>v.id===selected);
  if(b){targetX=b.x;targetZ=b.z;dist=Math.min(dist,150);clampCamera();cameraChanged=true;}
 }
 if(d.navFocus&&d.navFocus!==window.lastNavFocus&&route.length>=2){
  window.lastNavFocus=d.navFocus;
  if(introActive)stopIntro(false);
  const a=route[0], b=route[route.length-1];
  const ax=a[0], az=a.length>=3?a[2]:a[1];
  const bx=b[0], bz=b.length>=3?b[2]:b[1];
  targetX=(ax+bx)/2; targetZ=(az+bz)/2;
  const span=Math.hypot(bx-ax,bz-az);
  dist=Math.max(120,Math.min(MAX_DIST,span*0.95+90));
  pitch=Math.max(pitch,0.52);
  clampCamera();cameraChanged=true;
 }
 if(d.evacFocus&&d.evacFocus!==window.lastEvacFocus&&evac&&Array.isArray(evac.incident)&&Array.isArray(evac.assembly)){
  window.lastEvacFocus=d.evacFocus;
  if(introActive)stopIntro(false);
  targetX=(evac.incident[0]+evac.assembly[0])/2;
  targetZ=(evac.incident[1]+evac.assembly[1])/2;
  const span=Math.hypot(evac.assembly[0]-evac.incident[0],evac.assembly[1]-evac.incident[1]);
  dist=Math.max(180,Math.min(MAX_DIST,span*0.95+110));
  pitch=Math.max(pitch,0.62);
  clampCamera();cameraChanged=true;
 }

 syncFxLoop();
 if(introActive)return;

 const visualChanged=cameraChanged||bldChanged||prevDark!==dark||prevSel!==selected||prevRouteLen!==route.length||route.length>0||prevDay!==dayPhase||prevWeather!==weather||evacChanged;

 if(paused){
  if(visualChanged)dirtyWhilePaused=true;
  if(prevDark!==dark||cameraChanged||prevDay!==dayPhase||prevWeather!==weather)update(true);
  return;
 }

 if(wasPaused&&dirtyWhilePaused){
  dirtyWhilePaused=false;
  update(true);
 }else if(visualChanged){
  update(cameraChanged);
 }
};

onmessage=e=>{
 if(e.source!==parent)return;
 if(window.location.origin&&window.location.origin!=='null'&&e.origin!==window.location.origin)return;
 try{window.receiveCampusConfig(e.data);}catch(_){}
};

function handleInitError(e){
 console.warn(e);
 $('err').hidden=false;
 if(e&&e.code==='NO_WEBGL2'){
  if(fallbackImg){fallbackImg.style.display='block';}
  canvas.style.display='none';
  $('err').textContent='当前浏览器未启用 WebGL 2，已切换为校园平面预览图';
 }else{
  $('err').textContent='三维场景资源加载失败，请检查网络连接后刷新重试';
 }
}

new ResizeObserver(()=>update(false)).observe(canvas);
notify('ready');
init().catch(handleInitError);
