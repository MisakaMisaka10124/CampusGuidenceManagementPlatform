"""Extract a compact textured campus scene with precomputed normals/lighting from exports/campus_model.glb."""
import array, gzip, io, json, math, random, struct
from pathlib import Path
from PIL import Image

import os, shutil, sys

root = Path(__file__).resolve().parents[1]
final_out = root / 'frontend/web/scene-assets'
# 先写到临时目录，全部成功后再替换，中途失败不会把已提交的资源改成半成品
out = root / 'frontend/web/scene-assets.build'

glb_path = next((p for p in (root / 'exports/campus_model.glb', root / 'model/campus_model.glb') if p.exists()), None)
if glb_path is None:
    sys.exit('找不到模型文件：需要 exports/campus_model.glb 或 model/campus_model.glb（二者均不在仓库中，需自行放置）')

print('Reading GLB:', glb_path)
with glb_path.open('rb') as f:
    if f.read(4) != b'glTF':
        sys.exit(f'{glb_path} 不是有效的 GLB 文件（缺少 glTF 文件头）')
    if struct.unpack('<I', f.read(4))[0] != 2:
        sys.exit(f'{glb_path} 不是 glTF 2.0')
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    f.seek(12)
    size, _ = struct.unpack('<II', f.read(8))
    g = json.loads(f.read(size))
    f.read(8)
    base = f.tell()

    def view(i):
        v = g['bufferViews'][i]
        f.seek(base + v.get('byteOffset', 0))
        return f.read(v['byteLength'])

    def attr(i, fmt):
        a = g['accessors'][i]
        v = g['bufferViews'][a['bufferView']]
        off = a.get('byteOffset', 0)
        stride = v.get('byteStride', struct.calcsize('<' + fmt))
        buf = view(a['bufferView'])
        count = a['count']
        if stride == struct.calcsize('<' + fmt):
            return list(struct.iter_unpack('<' + fmt, buf[off:off + count * stride]))
        return [struct.unpack_from('<' + fmt, buf, off + k * stride) for k in range(count)]

    # Build 8x14 material texture atlas (supports up to 112 materials) + export skybox.jpg
    cols = 8
    rows = max(14, math.ceil(len(g['materials']) / cols))
    atlas = Image.new('RGB', (cols * 256, rows * 256), 'white')
    skybox_mat_idx = 10
    for i, m in enumerate(g['materials']):
        p = m.get('pbrMetallicRoughness', {})
        tex = p.get('baseColorTexture')
        fac = p.get('baseColorFactor', [1.0, 1.0, 1.0, 1.0])
        base_rgb = tuple(max(0, min(255, int(round(c * 255)))) for c in fac[:3])
        im = Image.new('RGB', (256, 256), base_rgb)
        if tex:
            img_idx = g['textures'][tex['index']]['source']
            raw = Image.open(io.BytesIO(view(g['images'][img_idx]['bufferView']))).convert('RGB')
            if m.get('name') == 'M_horizon':
                skybox_mat_idx = i
                raw.resize((2048, 256), Image.Resampling.LANCZOS).save(out / 'skybox.jpg', quality=90)
            im = raw.resize((256, 256), Image.Resampling.LANCZOS)
            if any(abs(c - 1.0) > 0.01 for c in fac[:3]):
                r_ch, g_ch, b_ch = im.split()
                r_ch = r_ch.point(lambda v: int(v * fac[0]))
                g_ch = g_ch.point(lambda v: int(v * fac[1]))
                b_ch = b_ch.point(lambda v: int(v * fac[2]))
                im = Image.merge('RGB', (r_ch, g_ch, b_ch))
        atlas.paste(im, ((i % cols) * 256, (i // cols) * 256))
    atlas.save(out / 'materials.jpg', quality=86)
    print(f'Atlas saved ({cols}x{rows} tiles, skybox mat={skybox_mat_idx})')

    def node_matrix(n):
        if 'matrix' in n:
            return n['matrix']
        tx, ty, tz = n.get('translation', [0.0, 0.0, 0.0])
        qx, qy, qz, qw = n.get('rotation', [0.0, 0.0, 0.0, 1.0])
        sx, sy, sz = n.get('scale', [1.0, 1.0, 1.0])
        x2, y2, z2 = qx + qx, qy + qy, qz + qz
        xx, xy, xz = qx * x2, qx * y2, qx * z2
        yy, yz, zz = qy * y2, qy * z2, qz * z2
        wx, wy, wz = qw * x2, qw * y2, qw * z2
        return [
            (1 - (yy + zz)) * sx, (xy + wz) * sx, (xz - wy) * sx, 0.0,
            (xy - wz) * sy, (1 - (xx + zz)) * sy, (yz + wx) * sy, 0.0,
            (xz + wy) * sz, (yz - wx) * sz, (1 - (xx + yy)) * sz, 0.0,
            tx, ty, tz, 1.0,
        ]

    rng = random.Random(24)
    meshdata = bytearray()
    manifest = []
    instances = {}
    skip_keywords = ['车辆', '栏片', '校灯', '落水管', '停车场 | 车辆']
    tree_keywords = ['分枝叶簇', '灌木', '树列', '混交林', '混交树群', '叶簇']

    # Keep ALL nodes including surrounding terrain (mesh 2), skybox (mesh 3), and suburban blocks (ix >= 5936)
    for ix, n in enumerate(g['nodes']):
        if 'mesh' not in n:
            continue
        mi = n['mesh']
        mat = node_matrix(n)
        name = g['meshes'][mi].get('name', '')
        if any(k in name for k in skip_keywords):
            continue
        tree = any(k in name for k in tree_keywords)
        if tree:
            # Keep lush tree density inside campus and moderate density in outer belt
            if rng.random() > (0.62 if ix < 5936 else 0.35):
                continue
        instances.setdefault(-1 if tree else mi, []).append(mat)

    def pack_normal(nx, ny, nz):
        l = math.sqrt(nx * nx + ny * ny + nz * nz)
        if l < 1e-8:
            return 128, 255, 128
        return (
            max(1, min(255, int(round((nx / l) * 127 + 128)))),
            max(1, min(255, int(round((ny / l) * 127 + 128)))),
            max(1, min(255, int(round((nz / l) * 127 + 128)))),
        )

    def pack(vs, ids, mids, norms):
        start = len(meshdata)
        for (x, y, z, u, v), mt, (nx, ny, nz) in zip(vs, mids, norms):
            # 24 bytes/vertex: 5 floats (pos+uv) + 4 uint8 (mat + precomputed normal biased by +128)
            meshdata.extend(struct.pack('<5f4B', x, y, z, u, v, mt, nx, ny, nz))
        ioft = len(meshdata)
        meshdata.extend(array.array('I', ids).tobytes())
        return [start, len(vs), ioft, len(ids)]

    for mi, inst in instances.items():
        verts = []
        idx = []
        mids = []
        norms = []
        if mi == -1:
            # Stylized low-poly instanced tree with precomputed smooth normals
            rings = [(0, .4), (6, .5), (5, 2.4), (8, 3.5), (11, 2.8), (14, .25)]
            for y, r in rings:
                for k in range(7):
                    a = k * math.tau / 7
                    cx, cz = math.cos(a), math.sin(a)
                    verts.append((cx * r, y, cz * r, 0.0, 0.0))
                    mids.append(20 if y < 6 else 22)
                    norms.append(pack_normal(cx * 0.8, 0.6 if y >= 5 else 0.1, cz * 0.8))
            for j in range(5):
                for k in range(7):
                    a = j * 7 + k
                    b = j * 7 + (k + 1) % 7
                    idx.extend([a, b, a + 7, b, b + 7, a + 7])
        else:
            is_surround = mi in (2, 3)
            area_eps = 0.0 if is_surround else 0.0001
            for p in g['meshes'][mi]['primitives']:
                at = p['attributes']
                pos = attr(at['POSITION'], 'fff')
                uv = attr(at['TEXCOORD_0'], 'ff') if 'TEXCOORD_0' in at else [(0.0, 0.0)] * len(pos)
                has_norm = 'NORMAL' in at
                src_norm = attr(at['NORMAL'], 'fff') if has_norm else None
                ai = p['indices']
                ct = g['accessors'][ai]['componentType']
                ids = [v[0] for v in attr(ai, {5125: 'I', 5123: 'H', 5121: 'B'}[ct])]
                mat_id = p.get('material', 0)

                if has_norm:
                    remap = {}
                    for a, b, c in zip(ids[::3], ids[1::3], ids[2::3]):
                        if area_eps > 0:
                            dx, dy, dz = (pos[b][j] - pos[a][j] for j in range(3))
                            ex, ey, ez = (pos[c][j] - pos[a][j] for j in range(3))
                            if (dy * ez - dz * ey) ** 2 + (dz * ex - dx * ez) ** 2 + (dx * ey - dy * ex) ** 2 < area_eps:
                                continue
                        for k in (a, b, c):
                            if k not in remap:
                                remap[k] = len(verts)
                                verts.append((*pos[k], *uv[k]))
                                mids.append(mat_id)
                                norms.append(pack_normal(*src_norm[k]))
                            idx.append(remap[k])
                else:
                    # Compute smooth vertex normals from faces
                    acc_n = [[0.0, 0.0, 0.0] for _ in range(len(pos))]
                    kept_tris = []
                    for a, b, c in zip(ids[::3], ids[1::3], ids[2::3]):
                        dx, dy, dz = (pos[b][j] - pos[a][j] for j in range(3))
                        ex, ey, ez = (pos[c][j] - pos[a][j] for j in range(3))
                        nx, ny, nz = dy * ez - dz * ey, dz * ex - dx * ez, dx * ey - dy * ex
                        if area_eps > 0 and nx * nx + ny * ny + nz * nz < area_eps:
                            continue
                        kept_tris.append((a, b, c))
                        for k in (a, b, c):
                            acc_n[k][0] += nx
                            acc_n[k][1] += ny
                            acc_n[k][2] += nz
                    remap = {}
                    for a, b, c in kept_tris:
                        for k in (a, b, c):
                            if k not in remap:
                                remap[k] = len(verts)
                                verts.append((*pos[k], *uv[k]))
                                mids.append(mat_id)
                                norms.append(pack_normal(*acc_n[k]))
                            idx.append(remap[k])
        if idx:
            manifest.append([*pack(verts, idx, mids, norms), inst])

with gzip.open(out / 'campus.bin.gz', 'wb', compresslevel=5) as o:
    o.write(meshdata)
(out / 'scene.json').write_text(json.dumps(manifest, separators=(',', ':')))
print('Scene ready:', len(manifest), 'meshes,', round(len(meshdata) / 1024 / 1024, 2), 'MB raw,',
      round((out / 'campus.bin.gz').stat().st_size / 1024 / 1024, 2), 'MB gz')

# 全部生成成功后才替换正式资源
final_out.mkdir(parents=True, exist_ok=True)
for name in ('skybox.jpg', 'materials.jpg', 'campus.bin.gz', 'scene.json'):
    if (out / name).exists():
        os.replace(out / name, final_out / name)
shutil.rmtree(out, ignore_errors=True)
print('已更新', final_out)
print('提醒：场景资源已变化，请把 scene.js、scene.html、lib/scene/browser.dart、lib/scene/native.dart 里的 v=N 同时加一，否则浏览器会读到旧缓存。')
