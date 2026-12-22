"""Extract a compact textured campus scene from the supplied Blender GLB."""
import array, gzip, io, json, math, random, struct
from pathlib import Path
from PIL import Image, ImageStat
root=Path(__file__).resolve().parents[1]
out=root/'frontend/web/scene-assets'
f=(root/'model/campus_model.glb').open('rb')
f.seek(12); size,_=struct.unpack('<II',f.read(8)); g=json.loads(f.read(size)); f.read(8); base=f.tell()
def view(i):
    v=g['bufferViews'][i]; f.seek(base+v.get('byteOffset',0)); return f.read(v['byteLength'])
def attr(i,fmt):
    a=g['accessors'][i]; return list(struct.iter_unpack('<'+fmt,view(a['bufferView'])))
atlas=Image.new('RGB',(2048,3584),'white')
colors=[]
for i,m in enumerate(g['materials']):
    p=m['pbrMetallicRoughness']; tex=p.get('baseColorTexture')
    im=Image.new('RGB',(256,256),'white')
    if tex:
        raw=Image.open(io.BytesIO(view(g['images'][g['textures'][tex['index']]['source']]['bufferView']))).convert('RGB')
        if m.get('name')=='M_horizon': raw.resize((2048,128),Image.Resampling.LANCZOS).save(out/'skybox.jpg',quality=88)
        im=raw.resize((256,256),Image.Resampling.LANCZOS)
    atlas.paste(im,((i%8)*256,(i//8)*256)); colors.append(ImageStat.Stat(im).mean)
atlas.save(out/'materials.jpg',quality=85)
rng=random.Random(24); meshdata=bytearray(); manifest=[]; instances={}
for ix,n in enumerate(g['nodes']):
    if 'mesh' not in n or ix>=5936: continue
    mi=n['mesh']; mat=n['matrix']; name=g['meshes'][mi]['name']
    if mi == 2 or any(k in name for k in ['车辆','栏片','校灯','落水管','停车场 | 车辆']): continue
    tree=any(k in name for k in ['分枝叶簇','灌木','树列','混交林','混交树群','叶簇'])
    if tree and rng.random()>.58: continue
    instances.setdefault(-1 if tree else mi,[]).append(mat)
def pack(vs,ids,mats):
    start=len(meshdata)
    for (x,y,z,u,v),mt in zip(vs,mats):meshdata.extend(struct.pack('<5fB3x',x,y,z,u,v,mt))
    ioft=len(meshdata); meshdata.extend(array.array('I',ids).tobytes()); return [start,len(vs),ioft,len(ids)]
for mi,inst in instances.items():
    verts=[]; idx=[]; mids=[]
    if mi==-1:
        for y,r in [(0,.4),(6,.5),(5,2.4),(8,3.5),(11,2.8),(14,.25)]:
            for k in range(7):
                a=k*math.tau/7;verts.append((math.cos(a)*r,y,math.sin(a)*r,0,0));mids.append(20 if y<6 else 22)
        for j in range(5):
            for k in range(7):
                a=j*7+k;b=j*7+(k+1)%7;idx.extend([a,b,a+7,b,b+7,a+7])
    else:
        for p in g['meshes'][mi]['primitives']:
            at=p['attributes']; pos=attr(at['POSITION'],'fff');uv=attr(at['TEXCOORD_0'],'ff') if 'TEXCOORD_0' in at else [(0,0)]*len(pos)
            ai=p['indices']; ids=[v[0] for v in attr(ai,{5125:'I',5123:'H',5121:'B'}[g['accessors'][ai]['componentType']])]
            # Drop subpixel trim while retaining roofs, walls, roads and landscape.
            remap={}
            for a,b,c in zip(ids[::3],ids[1::3],ids[2::3]):
                x,y,z=pos[a];dx,dy,dz=(pos[b][j]-pos[a][j] for j in range(3));ex,ey,ez=(pos[c][j]-pos[a][j] for j in range(3))
                if (dy*ez-dz*ey)**2+(dz*ex-dx*ez)**2+(dx*ey-dy*ex)**2<.0001:continue
                for k in (a,b,c):
                    if k not in remap:
                        remap[k]=len(verts);verts.append((*pos[k],*uv[k]));mids.append(p.get('material',0))
                    idx.append(remap[k])
    if idx:manifest.append([*pack(verts,idx,mids),inst])
with gzip.open(out/'campus.bin.gz','wb',compresslevel=5) as o:o.write(meshdata)
(out/'scene.json').write_text(json.dumps(manifest,separators=(',',':')))
print('Scene ready:', len(manifest),'meshes')
