const $=id=>document.getElementById(id), canvas=document.querySelector('canvas'), gl=canvas.getContext('webgl2',{antialias:true,alpha:false,powerPreference:'high-performance'});
const ASSET_VER='?v=7';
const FOV_Y=48*Math.PI/180;
const MIN_DIST=28, MAX_DIST=430;
const MIN_PITCH=0.16, MAX_PITCH=1.10;
const SKY_CX=0, SKY_CZ=140;

// 110 3D building bounding sub-boxes [minX,minY,minZ,maxX,maxY,maxZ] for real-time building label occlusion culling
const OCCLUDERS=[[-56.0,0.0,-183.6,-28.0,48.5,-168.0],[0.0,0.0,-160.8,28.0,48.7,-140.0],[0.0,0.0,-140.0,28.0,50.3,-119.8],[-82.7,0.0,-168.0,-56.0,47.4,-153.5],[-83.9,0.0,-190.4,-56.0,50.3,-168.0],[-56.0,0.0,-168.0,-28.0,48.6,-140.0],[-28.0,0.1,-168.0,-0.0,48.6,-140.0],[28.0,-0.0,-168.0,56.0,42.4,-140.2],[28.1,0.0,-139.9,56.0,35.0,-121.1],[-28.0,0.0,-140.0,-0.0,43.8,-130.1],[-28.0,0.1,-179.9,-2.1,41.2,-168.0],[-42.1,0.0,-140.0,-28.1,9.4,-134.5],[84.0,-0.0,-140.0,105.3,38.1,-112.0],[84.0,-0.0,-168.0,107.8,25.6,-140.0],[56.0,0.0,-139.9,84.0,40.5,-112.0],[84.1,0.1,-187.4,107.7,21.7,-168.0],[56.1,-0.0,-195.5,84.0,25.6,-168.0],[56.0,0.0,-168.0,84.0,25.6,-140.0],[56.0,-0.0,-84.0,82.9,25.3,-62.8],[56.0,-0.0,-112.0,84.0,40.5,-84.0],[46.7,-0.0,-83.8,56.0,25.3,-67.4],[84.0,0.0,-112.0,95.4,39.6,-85.8],[-139.9,-0.0,-224.0,-112.0,40.5,-196.0],[-129.2,-0.0,-248.4,-112.0,25.4,-224.0],[-112.0,-0.0,-251.7,-84.0,25.6,-224.0],[-112.0,0.0,-224.0,-84.0,33.7,-196.0],[-84.0,-0.0,-251.1,-56.4,25.6,-224.0],[-84.0,-0.0,-224.0,-68.8,25.6,-200.8],[-155.4,-0.0,-168.0,-140.0,25.3,-145.5],[-151.6,0.0,-195.9,-140.0,32.4,-168.0],[-140.0,-0.0,-196.0,-112.0,40.5,-168.0],[-140.0,-0.0,-168.0,-122.0,25.3,-141.8],[-112.0,0.0,-196.0,-84.1,35.8,-176.1],[-286.7,-0.2,37.7,-280.0,8.5,49.8],[-280.0,-0.2,39.6,-273.3,8.5,50.3],[-97.1,0.0,155.8,-86.8,24.2,167.8],[-82.6,0.0,154.4,-57.3,21.8,167.7],[-95.6,0.0,224.0,-86.7,21.8,227.8],[-95.6,0.2,196.6,-84.6,24.2,224.0],[-96.3,0.4,168.0,-85.3,24.2,194.5],[-81.2,0.0,196.3,-59.2,21.7,223.9],[-82.2,0.0,168.4,-57.0,21.5,194.2],[-55.6,0.0,154.7,-35.2,24.2,168.0],[-49.9,0.0,196.0,-34.3,24.2,223.7],[-55.2,0.0,168.1,-35.0,24.2,195.6],[0.9,0.0,181.1,27.9,24.2,195.5],[5.6,0.0,224.4,24.0,24.2,251.6],[5.3,0.0,196.3,26.3,24.2,223.7],[28.1,0.0,180.8,54.7,24.2,195.7],[58.3,0.0,252.1,78.0,21.8,279.9],[34.0,0.0,225.8,55.1,24.2,251.6],[28.1,0.0,196.3,54.4,24.2,223.7],[58.6,0.0,225.5,82.2,21.7,252.0],[-80.7,0.0,327.1,-62.5,24.2,335.9],[-79.5,0.0,364.3,-56.3,24.3,391.2],[-79.9,0.4,336.2,-62.3,24.3,364.0],[-26.2,0.0,392.4,-0.1,24.2,401.9],[-70.3,0.0,392.6,-56.2,22.0,402.7],[-55.9,0.0,380.9,-28.5,22.0,388.2],[-55.5,0.4,393.0,-28.2,24.3,402.1],[31.3,0.0,324.9,49.5,24.2,335.7],[28.3,0.0,364.1,50.7,24.3,390.6],[32.1,0.4,336.0,49.7,24.3,362.4],[28.1,0.0,392.2,39.5,22.0,400.8],[0.2,0.0,379.3,27.9,24.3,392.0],[0.6,0.2,392.0,27.9,24.3,400.8],[-167.9,0.0,310.0,-150.8,12.1,333.6],[-177.5,0.0,310.5,-169.7,12.1,334.1],[-155.8,0.0,353.4,-140.2,9.5,362.2],[-139.6,0.0,353.4,-128.7,9.5,361.7],[-138.0,0.0,368.0,-130.5,9.6,378.6],[-153.3,0.0,368.5,-145.9,9.6,379.1],[67.0,0.0,310.4,77.2,14.2,335.9],[86.5,0.0,308.0,111.4,15.9,335.8],[68.7,0.0,392.0,83.0,14.2,397.3],[86.4,0.0,230.7,111.9,15.8,252.0],[66.4,0.0,280.4,77.0,14.2,307.8],[112.2,0.0,229.8,139.1,14.4,251.7],[140.7,0.0,236.7,149.4,14.2,251.7],[112.0,0.0,253.3,140.0,16.7,279.9],[86.4,0.0,252.0,111.9,16.7,279.7],[84.1,0.0,336.3,111.9,16.7,357.5],[112.1,0.0,336.0,139.7,16.7,362.2],[112.5,12.9,364.9,139.7,16.4,390.9],[140.3,0.2,365.0,152.3,16.4,391.8],[140.0,0.2,336.2,151.8,16.4,363.5],[68.2,0.2,364.0,83.6,14.2,392.0],[67.6,0.2,336.0,83.5,15.4,364.0],[140.1,0.2,308.2,151.2,16.3,335.8],[140.0,0.2,280.7,150.6,16.3,306.4],[140.0,0.2,252.3,150.0,14.5,279.4],[115.1,0.1,308.2,139.6,18.7,336.0],[121.1,0.1,280.2,139.7,16.5,307.7],[208.0,0.0,234.3,222.4,15.2,251.9],[170.0,0.0,284.8,181.6,11.8,306.5],[208.6,0.0,280.6,222.8,14.0,303.6],[208.0,0.0,252.1,222.2,14.0,274.9],[224.0,0.0,314.5,251.3,12.3,335.9],[255.2,0.0,323.0,266.5,11.5,335.3],[252.0,0.0,336.1,274.0,11.5,356.7],[228.1,0.0,336.6,252.0,13.3,363.9],[1.4,0.0,423.4,25.5,23.7,447.5],[0.1,0.0,504.7,15.2,23.7,510.1],[6.4,0.0,476.2,24.6,23.8,502.7],[5.7,0.0,449.5,23.8,23.8,476.0],[28.8,0.0,422.9,54.9,23.8,447.9],[56.6,0.0,504.5,61.0,21.4,520.7],[44.9,0.0,504.8,55.9,23.8,521.0],[34.6,0.0,476.6,55.6,23.8,502.8],[33.8,0.0,448.6,54.9,23.8,475.9]];
const SHADOW_FLAGS=[0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,0,0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,0,1,1,0,1,1,1,0,1,1,1,0,0,0,1,1,0,1,0,0,0,1,1,0,0,0,0,0,0,1,0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,1,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,0,1,1,1,1,1,1,1,1,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,0,1,1,1,1,0,0,1,1,1,1,1,0,1,0,1,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0];

let yaw=2.7624, pitch=0.29, dist=215, targetX=4, targetY=10, targetZ=-215;
let geometry=[], shadowGeometry=[], buildings=[], selected='', heat=false, dark=false, paused=false, interacting=false;
let hour=10, route=[], scheduled=false, ready=false, idleTimer=null;
let texAtlas=null, texSkybox=null, vpMat=new Float32Array(16);

const notify=(kind,data={})=>parent.postMessage(JSON.stringify({kind,...data}),location.origin);
const visible=['main','track','home','arts','dining','courts'];

function markInteracting(){
 interacting=true;
 if(idleTimer)clearTimeout(idleTimer);
 idleTimer=setTimeout(()=>{
  interacting=false;
  if(!paused)update(true);
 },120);
}

function clampCamera(){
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
 const ux=-sz*fy, uy=sz*fx-sx*fz, uz=sx*fy;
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

// Fast 3D slab ray-AABB intersection (t in [0.02, 0.90]) to hide building pins occluded by foreground buildings
function rayOccluded(ex,ey,ez,tx,ty,tz,bx,bz){
 const dx=tx-ex, dy=ty-ey, dz=tz-ez;
 const invX=Math.abs(dx)>1e-6?1/dx:1e9;
 const invY=Math.abs(dy)>1e-6?1/dy:1e9;
 const invZ=Math.abs(dz)>1e-6?1/dz:1e9;
 for(let i=0;i<OCCLUDERS.length;i++){
  const o=OCCLUDERS[i];
  if(bx>=o[0]-14&&bx<=o[3]+14&&bz>=o[2]-14&&bz<=o[5]+14)continue;
  let t1=(o[0]-ex)*invX, t2=(o[3]-ex)*invX;
  let tmin=Math.min(t1,t2), tmax=Math.max(t1,t2);
  t1=(o[1]-ey)*invY; t2=(o[4]-ey)*invY;
  tmin=Math.max(tmin,Math.min(t1,t2)); tmax=Math.min(tmax,Math.max(t1,t2));
  if(tmax<tmin)continue;
  t1=(o[2]-ez)*invZ; t2=(o[5]-ez)*invZ;
  tmin=Math.max(tmin,Math.min(t1,t2)); tmax=Math.min(tmax,Math.max(t1,t2));
  if(tmax>=Math.max(0.02,tmin)&&tmin<0.90)return true;
 }
 return false;
}

function isBuildingOccluded(b,ex,ey,ez){
 if(b.id===selected)return false;
 const topY=b.kind==='教学'?38:16;
 const midY=b.kind==='教学'?20:9;
 return rayOccluded(ex,ey,ez,b.x,topY,b.z,b.x,b.z) ||
        (pitch<0.48 && rayOccluded(ex,ey,ez,b.x,midY,b.z,b.x,b.z));
}

const svg=(type,attrs)=>{const e=document.createElementNS('http://www.w3.org/2000/svg',type);Object.entries(attrs).forEach(([k,v])=>e.setAttribute(k,v));return e};

function drawLabels(){
 const pins=$('pins'),overlay=$('overlay');pins.replaceChildren();overlay.replaceChildren();
 const [ex,ey,ez]=getEye();
 const used=[];
 const showAll=dist<175;
 for(const b of [...buildings].sort((a,b)=>Number(b.id===selected)-Number(a.id===selected))){
  if(!visible.includes(b.id)&&b.id!==selected&&!showAll)continue;
  const labelY=b.kind==='教学'?44:18;
  const p=project(b.x,labelY,b.z);
  if(!p)continue;
  const [x,y,w]=p;
  if(x<-60||x>canvas.clientWidth+60||y<-40||y>canvas.clientHeight+40)continue;
  if(isBuildingOccluded(b,ex,ey,ez))continue;
  if(heat){
   const v=people(b,hour);
   const rScale=Math.max(0.45,Math.min(2.2,240/w));
   overlay.append(svg('ellipse',{cx:x,cy:y+12,rx:Math.round(42*rScale),ry:Math.round(23*rScale),fill:v>490?'#ef4444':v>240?'#f59e0b':'#10b981',opacity:.52}));
  }
  if(used.some(q=>Math.abs(q[0]-x)<103&&Math.abs(q[1]-y)<42))continue;
  used.push([x,y]);
  const btn=document.createElement('button');
  btn.className='pin'+(b.id===selected?' sel':'');
  btn.textContent=b.name+(heat?' '+people(b,hour)+'人':'');
  btn.style.left=x+'px';btn.style.top=y+'px';
  btn.onclick=()=>pick(b);
  pins.append(btn);
 }
 if(route.length){
  const pts=route.map(r=>r.length>=3?project(r[0],r[1]+0.9,r[2]):project(r[0],2.2,r[1])).filter(Boolean);
  if(pts.length>1){
   const dStr=pts.map(p=>p[0].toFixed(1)+','+p[1].toFixed(1)).join(' ');
   overlay.append(svg('polyline',{points:dStr,stroke:'rgba(37,99,235,0.34)','stroke-width':12,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
   overlay.append(svg('polyline',{points:dStr,stroke:'#2563eb','stroke-width':6,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
   overlay.append(svg('polyline',{points:dStr,stroke:'#dbeafe','stroke-width':2.5,'stroke-dasharray':'8 6','stroke-linecap':'round','stroke-linejoin':'round',fill:'none',class:'nav-dash'}));
   const s=pts[0], e=pts[pts.length-1];
   overlay.append(svg('circle',{cx:s[0],cy:s[1],r:11,fill:'#10b981',stroke:'#fff','stroke-width':2.5}));
   const st=svg('text',{x:s[0],y:s[1],class:'nav-marker'});st.textContent='起';overlay.append(st);
   overlay.append(svg('circle',{cx:e[0],cy:e[1],r:11,fill:'#ef4444',stroke:'#fff','stroke-width':2.5}));
   const et=svg('text',{x:e[0],y:e[1],class:'nav-marker'});et.textContent='终';overlay.append(et);
  }
 }
 if(heat){
  const from=buildings.find(b=>b.id==='home'),to=buildings.find(b=>b.id===(hour>=11&&hour<=13?'dining':'main'));
  if(from&&to){
   const [a,b]=hour>17?[to,from]:[from,to];
   const p=project(a.x,10,a.z),q=project(b.x,10,b.z);
   if(p&&q){
    overlay.append(svg('line',{x1:p[0],y1:p[1],x2:q[0],y2:q[1],stroke:'#2563eb','stroke-width':4,'stroke-dasharray':'7 6'}));
    const theta=Math.atan2(q[1]-p[1],q[0]-p[0]);
    overlay.append(svg('path',{d:'M 0 0 L -16 -7 L -16 7 Z',fill:'#2563eb',transform:'translate('+q[0]+' '+q[1]+') rotate('+theta*180/Math.PI+')'}));
   }
  }
 }
}

function people(b){return b.people;}
function pick(b){selected=b.id;notify('select',{id:b.id});update(true);}
function update(force=false){
 if(paused&&!force)return;
 if(!scheduled){
  scheduled=true;
  requestAnimationFrame(()=>{
   scheduled=false;
   if(paused&&!force)return;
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
 vec3 sunDir=normalize(vec3(-0.52,0.78,-0.35));
 float ndl=max(dot(n,sunDir),0.0);
 float backFill=max(dot(n,-sunDir),0.0)*0.12;
 float hemi=n.y*0.5+0.5;
 vec3 skyAmbient=mix(vec3(0.58,0.60,0.62),vec3(0.78,0.84,0.91),hemi);
 vec3 sunColor=vec3(1.03,0.99,0.93)*(ndl*0.48+backFill);
 vLight=skyAmbient*0.74+sunColor;
 float camDist=length(w.xz-uEye.xz);
 vFog=clamp((camDist-750.0)/950.0,0.0,0.48);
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
uniform float uDark;
out vec4 color;
void main(){
 vec3 skyTop=mix(vec3(0.567,0.688,0.790),vec3(0.09,0.14,0.22),uDark);
 if(pass==1){
  if(world.y<1.6)discard;
  color=vec4(mix(vec3(0.34,0.41,0.36),vec3(0.09,0.13,0.18),uDark),1.0);
  return;
 }
 if(material==10){
  float v=clamp(tex.y,0.004,0.996);
  vec3 sky=texture(skybox,vec2(fract(tex.x),v)).rgb;
  sky=mix(sky,sky*vec3(0.28,0.35,0.48),uDark);
  float topBlend=smoothstep(0.005,0.11,v);
  color=vec4(mix(skyTop,sky,topBlend),1.0);
  return;
 }
 if(material==9 && length(world.xz-vec2(0.0,140.0))>982.0)discard;
 vec2 cell=vec2(float(material%8),float(material/8));
 vec3 albedo=texture(atlas,(cell+0.006+0.988*fract(tex))/vec2(8.0,14.0)).rgb;
 if(material>=20&&material<=24)albedo=material==20?vec3(0.42,0.36,0.29):vec3(0.34,0.52,0.31);
 if(material==79||material==85)albedo=vec3(0.36,0.63,0.70);
 vec3 lit=albedo*mix(vLight,vLight*vec3(0.42,0.48,0.62),uDark);
 vec3 fogCol=mix(vec3(0.68,0.77,0.85),vec3(0.11,0.16,0.25),uDark);
 color=vec4(mix(lit,fogCol,vFog),1.0);
}`;

let prog,uVP,uEye,uPass,uDark;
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
 if(!ready)return;
 canvas.style.backgroundImage='none';
 const maxDpr=interacting?1.35:2.0;
 const d=Math.min(devicePixelRatio||1,maxDpr), w=canvas.clientWidth, h=canvas.clientHeight;
 const tw=Math.max(1,Math.round(w*d)), th=Math.max(1,Math.round(h*d));
 if(canvas.width!==tw||canvas.height!==th){canvas.width=tw;canvas.height=th;}
 gl.viewport(0,0,canvas.width,canvas.height);
 if(dark)gl.clearColor(0.09,0.14,0.22,1.0);
 else gl.clearColor(0.567,0.688,0.790,1.0);
 gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
 gl.activeTexture(gl.TEXTURE0);gl.bindTexture(gl.TEXTURE_2D,texAtlas);
 gl.activeTexture(gl.TEXTURE1);gl.bindTexture(gl.TEXTURE_2D,texSkybox);
 const [ex,ey,ez]=getEye();
 gl.uniformMatrix4fv(uVP,false,vpMat);
 gl.uniform3f(uEye,ex,ey,ez);
 gl.uniform1f(uDark,dark?1.0:0.0);
 gl.uniform1i(uPass,1);
 for(let i=0;i<shadowGeometry.length;i++)draw(shadowGeometry[i]);
 gl.uniform1i(uPass,0);
 for(let i=0;i<geometry.length;i++)draw(geometry[i]);
}

async function init(){
 if(!gl)throw Error('此设备未启用 WebGL 2');
 prog=gl.createProgram();
 gl.attachShader(prog,shader(gl.VERTEX_SHADER,vert));
 gl.attachShader(prog,shader(gl.FRAGMENT_SHADER,frag));
 gl.linkProgram(prog);
 if(!gl.getProgramParameter(prog,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(prog));
 gl.useProgram(prog);
 uVP=gl.getUniformLocation(prog,'uVP');
 uEye=gl.getUniformLocation(prog,'uEye');
 uPass=gl.getUniformLocation(prog,'pass');
 uDark=gl.getUniformLocation(prog,'uDark');
 const asset='scene-assets/';
 const [manifest,bin,atlasImg,skyImg]=await Promise.all([
  fetch(asset+'scene.json'+ASSET_VER).then(r=>r.json()),
  fetch(asset+'campus.bin.gz'+ASSET_VER).then(r=>new Response(r.body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer()),
  createImageBitmap(await (await fetch(asset+'materials.jpg'+ASSET_VER)).blob()),
  createImageBitmap(await (await fetch(asset+'skybox.jpg'+ASSET_VER)).blob()),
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
 ready=true;$('err').hidden=true;update(true);
}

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

canvas.oncontextmenu=e=>e.preventDefault();
canvas.onpointerdown=e=>{
 paused=false;document.body.classList.remove('paused');
 canvas.setPointerCapture(e.pointerId);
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
   const pt=buildings.map(b=>{const p=project(b.x,12,b.z);return p?[Math.hypot(p[0]-e.clientX,p[1]-e.clientY),b]:null;}).filter(Boolean).sort((a,b)=>a[0]-b[0])[0];
   if(pt&&pt[0]<42)pick(pt[1]);
  }
  if(pointers.size===0)tapCandidate=null;
 }else if(mouseDrag){
  if(!mouseDrag.rotate&&Math.hypot(e.clientX-mouseDrag.sx,e.clientY-mouseDrag.sy)<6){
   const pt=buildings.map(b=>{const p=project(b.x,12,b.z);return p?[Math.hypot(p[0]-e.clientX,p[1]-e.clientY),b]:null;}).filter(Boolean).sort((a,b)=>a[0]-b[0])[0];
   if(pt&&pt[0]<36)pick(pt[1]);
  }
  mouseDrag=null;
 }
}
canvas.onpointerup=handlePointerEnd;
canvas.onpointercancel=handlePointerEnd;

canvas.onwheel=e=>{paused=false;document.body.classList.remove('paused');e.preventDefault();changeZoom(Math.exp(-e.deltaY*0.0015));};
canvas.onkeydown=e=>{
 const delta={ArrowDown:[0,-30],ArrowUp:[0,30],ArrowLeft:[30,0],ArrowRight:[-30,0]}[e.key];
 if(delta){e.preventDefault();markInteracting();pan(...delta);update(true);}
 else if(e.key==='['){markInteracting();yaw+=0.12;update(true);}
 else if(e.key===']'){markInteracting();yaw-=0.12;update(true);}
};

onmessage=e=>{
 if(e.origin!==location.origin||e.source!==parent)return;
 const d=JSON.parse(e.data);
 if(typeof d.paused==='boolean'){
  const wasPaused=paused;
  paused=d.paused;
  document.body.classList.toggle('paused',paused);
  if(paused&&d.onlyPause)return;
  if(wasPaused&&!paused&&!d.buildings){update(true);return;}
 }
 if(!Array.isArray(d.buildings))return;
 const prevDark=dark, prevHeat=heat, prevHour=hour, prevSel=selected;
 const prevRouteLen=route.length;
 buildings=d.buildings;selected=d.selected;hour=d.hour;route=d.route||[];
 dark=!!d.dark;heat=!!d.heat;
 document.body.classList.toggle('dark',dark);
 let cameraChanged=false;
 if(d.focus&&d.focus!==window.lastFocus){
  window.lastFocus=d.focus;
  const b=buildings.find(v=>v.id===selected);
  if(b){targetX=b.x;targetZ=b.z;dist=Math.min(dist,150);clampCamera();cameraChanged=true;}
 }
 if(d.navFocus&&d.navFocus!==window.lastNavFocus&&route.length>=2){
  window.lastNavFocus=d.navFocus;
  const a=route[0], b=route[route.length-1];
  const ax=a[0], az=a.length>=3?a[2]:a[1];
  const bx=b[0], bz=b.length>=3?b[2]:b[1];
  targetX=(ax+bx)/2; targetZ=(az+bz)/2;
  const span=Math.hypot(bx-ax,bz-az);
  dist=Math.max(120,Math.min(MAX_DIST,span*0.95+90));
  pitch=Math.max(pitch,0.52);
  clampCamera();cameraChanged=true;
 }
 if(cameraChanged||prevDark!==dark||prevHeat!==heat||(heat&&prevHour!==hour)||prevSel!==selected||prevRouteLen!==route.length||route.length>0){
  update(cameraChanged);
 }
};
new ResizeObserver(()=>update(false)).observe(canvas);
notify('ready');
init().catch(e=>{$('err').textContent='校园平面视图';console.warn(e);update(true);});
