const $=id=>document.getElementById(id), canvas=document.querySelector('canvas'), gl=canvas.getContext('webgl2',{antialias:true,alpha:true});
let angle=1.02,tilt=.73,zoom=1,panX=0,panZ=0,geometry=[],buildings=[],selected='',heat=false,hour=10,route=[],scheduled=false,ready=false;
const notify=(kind,data={})=>parent.postMessage(JSON.stringify({kind,...data}),location.origin);
const visible=['main','track','home','arts','dining','courts'];
const scale=()=>Math.min(canvas.clientWidth/1190,canvas.clientHeight/760)*zoom;
function project(x,y,z){const c=Math.cos(angle),s=Math.sin(angle),t=tilt,k=scale();x-=panX-40;z-=panZ+65;return [canvas.clientWidth/2+(x*c+z*s)*k,canvas.clientHeight*.54+((-x*s+z*c)*Math.sin(t)-y*Math.cos(t))*k]}
const svg=(type,attrs)=>{const e=document.createElementNS('http://www.w3.org/2000/svg',type);Object.entries(attrs).forEach(([k,v])=>e.setAttribute(k,v));return e};
function drawLabels(){const pins=$('pins'),overlay=$('overlay');pins.replaceChildren();overlay.replaceChildren();
 const used=[];for(const b of [...buildings].sort((a,b)=>Number(b.id===selected)-Number(a.id===selected))){
 if(!visible.includes(b.id)&&b.id!==selected&&zoom<1.8)continue;
 const [x,y]=project(b.x,b.kind==='教学'?44:18,b.z);
 if(heat){const v=people(b,hour);overlay.append(svg('ellipse',{cx:x,cy:y+12,rx:Math.max(22,45*scale()),ry:Math.max(13,25*scale()),fill:v>490?'#d97042':v>240?'#e6ae44':'#54aa83',opacity:.55}));}
 if(used.some(p=>Math.abs(p[0]-x)<103&&Math.abs(p[1]-y)<42))continue;used.push([x,y]);const btn=document.createElement('button');btn.className='pin'+(b.id===selected?' sel':'');btn.textContent=b.name+(heat?' '+people(b,hour)+'人':'');btn.style.left=x+'px';btn.style.top=y+'px';btn.onclick=()=>pick(b);pins.append(btn);}
 const path=(points,color)=>overlay.append(svg('polyline',{points:points.map(p=>project(p[0],4,p[1]).join(',')).join(' '),stroke:color,'stroke-width':5,'stroke-linecap':'round','stroke-linejoin':'round',fill:'none'}));
 if(route.length)path(route,'#267ed4');
 if(heat){const from=buildings.find(b=>b.id==='home'),to=buildings.find(b=>b.id===(hour>=11&&hour<=13?'dining':'main'));if(from&&to){const [a,b]=hour>17?[to,from]:[from,to];const p=project(a.x,10,a.z),q=project(b.x,10,b.z);overlay.append(svg('line',{x1:p[0],y1:p[1],x2:q[0],y2:q[1],stroke:'#267a65','stroke-width':4,'stroke-dasharray':'7 6'}));const theta=Math.atan2(q[1]-p[1],q[0]-p[0]);overlay.append(svg('path',{d:'M 0 0 L -16 -7 L -16 7 Z',fill:'#267a65',transform:'translate('+q.join(' ')+') rotate('+theta*180/Math.PI+')'}));}}
 $('compass').style.transform='rotate('+(-angle)+'rad)';}
function people(b){return b.people;}
function pick(b){selected=b.id;notify('select',{id:b.id});update()}
function update(){if(!scheduled){scheduled=true;requestAnimationFrame(()=>{scheduled=false;render();drawLabels()})}}
const vert=`#version 300 es
layout(location=0) in vec3 p; layout(location=1) in vec2 uv;layout(location=2) in float mat;layout(location=3) in mat4 model;
uniform vec4 camera;uniform vec4 viewport;uniform int pass;out vec3 world;out vec2 tex;flat out int material;
void main(){world=(model*vec4(p,1.)).xyz;vec3 w=world;if(pass==1){w.x+=w.y*.40;w.z+=w.y*.27;w.y=.025;}float x=w.x-camera.z,z=w.z-camera.w;float c=cos(camera.x),s=sin(camera.x),t=camera.y;float d=-x*s+z*c;
gl_Position=vec4((x*c+z*s)*viewport.x,(w.y*cos(t)-d*sin(t))*viewport.y-.08,-(d*cos(t)+w.y*sin(t))*.00042,1);tex=uv;material=int(mat+.5);}`;
const frag=`#version 300 es
precision highp float;precision highp int;in vec3 world;in vec2 tex;flat in int material;uniform sampler2D atlas;uniform int pass;out vec4 color;
void main(){if(world.x< -425.||world.x>345.||world.z< -430.||world.z>565.)discard;
if(pass==1){if(world.y<2.)discard;color=vec4(.39,.48,.37,1);return;}
if(material==120){color=vec4(.70,.78,.60,1);return;}if(material==121){color=vec4(.53,.62,.50,1);return;}
vec2 cell=vec2(material%8,material/8);vec3 albedo=texture(atlas,(cell+.005+.99*fract(tex))/vec2(8.,14.)).rgb;
if(material>=20&&material<=24)albedo=material==20?vec3(.43,.38,.30):vec3(.35,.53,.32);
if(material==79||material==85)albedo=vec3(.42,.68,.68);
vec3 norm=normalize(cross(dFdx(world),dFdy(world)));float light=.79+.25*abs(dot(norm,normalize(vec3(-.58,.80,-.28))));
color=vec4(mix(albedo,vec3(.9,.94,.84),.12)*light,1);}`;
let prog,cam,vp,pass,base;
function shader(type,src){const obj=gl.createShader(type);gl.shaderSource(obj,src);gl.compileShader(obj);if(!gl.getShaderParameter(obj,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(obj));return obj;}
function buffer(target,data){const b=gl.createBuffer();gl.bindBuffer(target,b);gl.bufferData(target,data,gl.STATIC_DRAW);return b;}
function mesh(vb,offset,ib,indexOffset,count,instances){const vao=gl.createVertexArray();gl.bindVertexArray(vao);gl.bindBuffer(gl.ARRAY_BUFFER,vb);for(const [i,n,t,o] of [[0,3,gl.FLOAT,0],[1,2,gl.FLOAT,12],[2,1,gl.UNSIGNED_BYTE,20]]){gl.enableVertexAttribArray(i);gl.vertexAttribPointer(i,n,t,false,24,offset+o)}gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,ib);buffer(gl.ARRAY_BUFFER,new Float32Array(instances.flat()));for(let i=0;i<4;i++){gl.enableVertexAttribArray(3+i);gl.vertexAttribPointer(3+i,4,gl.FLOAT,false,64,16*i);gl.vertexAttribDivisor(3+i,1)}return {vao,indexOffset,count,n:instances.length}}
function draw(m){gl.bindVertexArray(m.vao);gl.drawElementsInstanced(gl.TRIANGLES,m.count,gl.UNSIGNED_INT,m.indexOffset,m.n)}
function render(){if(!ready){const k=scale(),[x,y]=project(-40,0,65);canvas.style.backgroundSize=(1190*k)+'px '+(760*k)+'px';canvas.style.backgroundPosition=(x-595*k)+'px '+(y-760*.54*k)+'px';return;}canvas.style.backgroundImage='none';const d=Math.min(devicePixelRatio,2),w=canvas.clientWidth,h=canvas.clientHeight;
if(canvas.width!==Math.round(w*d)||canvas.height!==Math.round(h*d)){canvas.width=Math.round(w*d);canvas.height=Math.round(h*d)}gl.viewport(0,0,canvas.width,canvas.height);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);gl.uniform4f(cam,angle,tilt,panX-40,panZ+65);gl.uniform4f(vp,2*scale()/w,2*scale()/h,0,0);gl.uniform1i(pass,0);draw(base);gl.uniform1i(pass,1);geometry.forEach(draw);gl.uniform1i(pass,0);geometry.forEach(draw);}
async function init(){if(!gl)throw Error('此设备未启用 WebGL 2');prog=gl.createProgram();gl.attachShader(prog,shader(gl.VERTEX_SHADER,vert));gl.attachShader(prog,shader(gl.FRAGMENT_SHADER,frag));gl.linkProgram(prog);if(!gl.getProgramParameter(prog,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(prog));gl.useProgram(prog);
 cam=gl.getUniformLocation(prog,'camera');vp=gl.getUniformLocation(prog,'viewport');pass=gl.getUniformLocation(prog,'pass');const asset='scene-assets/';
 const [manifest,bin,img]=await Promise.all([fetch(asset+'scene.json').then(r=>r.json()),fetch(asset+'campus.bin.gz').then(r=>new Response(r.body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer()),createImageBitmap(await (await fetch(asset+'materials.jpg')).blob())]);
 gl.bindTexture(gl.TEXTURE_2D,gl.createTexture());gl.texImage2D(gl.TEXTURE_2D,0,gl.RGB,gl.RGB,gl.UNSIGNED_BYTE,img);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
 const vb=buffer(gl.ARRAY_BUFFER,bin),ib=buffer(gl.ELEMENT_ARRAY_BUFFER,bin);geometry=manifest.map(([o,v,i,n,ms])=>mesh(vb,o,ib,i,n,ms));
 const corners=[[-425,-430],[345,-430],[345,565],[-425,565]],verts=new ArrayBuffer(12*24),fv=new Float32Array(verts),bv=new Uint8Array(verts);
 for(let i=0;i<12;i++){const [x,z]=corners[i%4];fv.set([x,i<8?-6:-17,z],i*6);bv[i*24+20]=i<4?120:121}
 const ids=[0,1,2,0,2,3];for(let i=0;i<4;i++){let j=(i+1)%4;ids.push(4+i,4+j,8+i,4+j,8+j,8+i)}
 base=mesh(buffer(gl.ARRAY_BUFFER,verts),0,buffer(gl.ELEMENT_ARRAY_BUFFER,new Uint32Array(ids)),0,ids.length,[[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]]);
 gl.enable(gl.DEPTH_TEST);gl.depthFunc(gl.LEQUAL);ready=true;$('err').hidden=true;update();}
function setHeat(v){heat=v;$('normal').classList.toggle('active',!v);$('density').classList.toggle('active',v);update()}
$('normal').onclick=()=>{setHeat(false);notify('layer',{heat:false})};$('density').onclick=()=>{setHeat(true);notify('layer',{heat:true})};
const changeZoom=f=>{zoom=Math.max(.65,Math.min(8,zoom*f));update()};$('plus').onclick=()=>changeZoom(1.25);$('minus').onclick=()=>changeZoom(.8);$('compass').onclick=()=>{angle=1.02;tilt=.73;zoom=1;panX=panZ=0;update()};$('full').onclick=()=>document.fullscreenElement?document.exitFullscreen():document.documentElement.requestFullscreen();
const pan=(dx,dy)=>{const c=Math.cos(angle),s=Math.sin(angle);dx/=scale();dy/=scale()*Math.sin(tilt);panX-=dx*c-dy*s;panZ-=dx*s+dy*c};
let drag;canvas.onpointerdown=e=>{canvas.setPointerCapture(e.pointerId);drag=[e.clientX,e.clientY,e.clientX,e.clientY,e.shiftKey||e.button===2]};canvas.oncontextmenu=e=>e.preventDefault();canvas.onpointermove=e=>{if(!drag)return;let dx=e.clientX-drag[0],dy=e.clientY-drag[1];if(drag[4]||!ready)pan(dx,dy);else{angle+=dx*.005;tilt=Math.max(.25,Math.min(1.45,tilt+dy*.004))}drag[0]=e.clientX;drag[1]=e.clientY;update()};canvas.onpointerup=e=>{if(drag&&Math.hypot(e.clientX-drag[2],e.clientY-drag[3])<6){const pt=buildings.map(b=>{const [x,y]=project(b.x,8,b.z);return [Math.hypot(x-e.clientX,y-e.clientY),b]}).sort((a,b)=>a[0]-b[0])[0];if(pt&&pt[0]<Math.max(26,45*scale()))pick(pt[1])}drag=null};canvas.onwheel=e=>{e.preventDefault();changeZoom(Math.exp(-e.deltaY*.0015))};canvas.onkeydown=e=>{const delta={ArrowDown:[0,-30],ArrowUp:[0,30],ArrowLeft:[30,0],ArrowRight:[-30,0]}[e.key];if(delta){e.preventDefault();pan(...delta)}else if(ready&&e.key==='[')angle-=.12;else if(ready&&e.key===']')angle+=.12;update()};
onmessage=e=>{if(e.origin!==location.origin||e.source!==parent)return;const d=JSON.parse(e.data);if(!Array.isArray(d.buildings))return;buildings=d.buildings;selected=d.selected;hour=d.hour;route=d.route||[];setHeat(d.heat);if(d.focus&&d.focus!==window.lastFocus){window.lastFocus=d.focus;const b=buildings.find(v=>v.id===selected);if(b){panX=b.x+40;panZ=b.z-65;zoom=2.1;update()}}};
new ResizeObserver(update).observe(canvas);notify('ready');init().catch(e=>{$('err').textContent='校园平面视图';console.warn(e);update()});
