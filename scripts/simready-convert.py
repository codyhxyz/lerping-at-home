#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = [
#   "usd-core==26.11", "numpy", "scipy", "pillow",
#   "meshoptimizer==0.2.30a0", "astc-encoder-py", "coacd", "mujoco==4.2.0",
# ]
# ///
"""Turn NVIDIA SimReady OpenUSD assets into what SimReadyData.swift draws.

    simready-convert.py fetch            download Sources/SimReady/assets.json's cast
    simready-convert.py convert [NAME…]  USD to NAME.simr and textures/HASH.ltex
    simready-convert.py bake [SPILL…]    drop them, with their own masses and
                                         friction, and record it: SPILL.simt
    simready-convert.py all              the three in turn

Meshes keep NVIDIA's UVs, normals and materials. A surface is simplified only
to within the set's `error`, and textures are packed at its `texture` size: the
published 4K maps are for a camera held against the object, not for a screenful.

NAME.simr   "SIMR" u32 version u32 jsonBytes, JSON, then from the next multiple
            of 16: vertices (28 bytes), indices (u32), components (float4)
HASH.ltex   "LTEX" u32 width height levels block srgb, then ASTC, largest first
SPILL.simt  "SIMT" u32 version u32 jsonBytes, JSON, then at the next multiple
            of 16: frames x bodies x (3 u16 position, 4 i16 quaternion)
"""

import concurrent.futures as cf
import hashlib
import io
import json
import math
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
CATALOG = json.loads((ROOT / "Sources/SimReady/assets.json").read_text())
SPILLS = json.loads((ROOT / "Sources/SimReady/spills.json").read_text())
OUT = ROOT / "build/simready"
# The downloads are gigabytes: linked worktrees share the main checkout's.
MAIN = Path(subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=ROOT,
                           capture_output=True, text=True, check=True).stdout.strip()).parent
SRC = MAIN / "build/simready-src"
HUB = f"https://huggingface.co"
VERSION = 1


def cast():
    return {name: group for group in CATALOG["sets"].values() for name in group["assets"]}


# MARK: fetch

def listing(name):
    kept = SRC / name / ".listing.json"
    if not kept.exists():
        url = (f"{HUB}/api/datasets/{CATALOG['dataset']}/tree/{CATALOG['revision']}/"
               f"{urllib.parse.quote(name)}?recursive=true&limit=1000")
        with urllib.request.urlopen(url) as reply:
            files = json.loads(reply.read(), strict=False)
        kept.parent.mkdir(parents=True, exist_ok=True)
        kept.write_text(json.dumps([[f["path"], f["size"]] for f in files if f["type"] == "file"]))
    return [(p, s) for p, s in json.loads(kept.read_text()) if "source_assets" not in p and "/.thumbs/" not in p]


def download(item):
    path, size = item
    to = SRC / path
    if to.exists() and to.stat().st_size == size:
        return
    assert ".." not in Path(path).parts and not Path(path).is_absolute(), path
    to.parent.mkdir(parents=True, exist_ok=True)
    part = to.with_name(to.name + ".part")
    url = f"{HUB}/datasets/{CATALOG['dataset']}/resolve/{CATALOG['revision']}/{urllib.parse.quote(path)}"
    urllib.request.urlretrieve(url, part)
    assert part.stat().st_size == size, f"{path}: short download"
    part.replace(to)


def fetch():
    # A stalled connection is an error, not a wait.
    socket.setdefaulttimeout(60)
    with cf.ThreadPoolExecutor(24) as pool:
        files = [f for found in pool.map(listing, cast()) for f in found]
        list(pool.map(download, files))
    print(f"OK    {len(files)} files, {sum(s for _, s in files) / 1e9:.1f} GB in {SRC}")


# MARK: textures

BLOCKS = {"albedo": 6, "orm": 6, "normal": 5}


def pack_texture(path, kind, size):
    """The ltex name for one image, encoding it if nobody has."""
    import astc_encoder as astc
    import numpy as np
    from PIL import Image
    Image.MAX_IMAGE_PIXELS = None
    data = path.read_bytes()
    name = hashlib.sha256(data + f"{kind}{size}{VERSION}".encode()).hexdigest()[:20]
    to = OUT / "textures" / f"{name}.ltex"
    if to.exists():
        return name
    image = Image.open(io.BytesIO(data)).convert("RGB")
    scale = min(1, size / max(image.size))
    # Whole powers of two keep every mip an exact half.
    w, h = (max(4, 1 << round(math.log2(s * scale))) for s in image.size)
    pixels = np.asarray(image, np.float32) / 255
    if kind == "albedo":
        pixels = np.where(pixels <= 0.04045, pixels / 12.92, ((pixels + 0.055) / 1.055) ** 2.4)

    def shrink(a, w, h):
        planes = [np.asarray(Image.fromarray(a[..., c]).resize((w, h), Image.BOX)) for c in range(3)]
        return np.stack(planes, -1)

    block = BLOCKS[kind]
    profile = astc.ASTCProfile.LDR_SRGB if kind == "albedo" else astc.ASTCProfile.LDR
    config = astc.ASTCConfig(profile, block, block, 1, 80)
    context = astc.ASTCContext(config)
    S = astc.ASTCSwizzleComponentSelector
    swizzle = astc.ASTCSwizzle(S.R, S.R, S.R, S.G) if kind == "normal" else astc.ASTCSwizzle(S.R, S.G, S.B, S.ONE)
    blobs = []
    level = shrink(pixels, w, h)
    while True:
        lh, lw = level.shape[:2]
        shown = level
        if kind == "normal":
            v = level * 2 - 1
            shown = v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-5) * 0.5 + 0.5
        elif kind == "albedo":
            shown = np.where(level <= 0.0031308, level * 12.92, 1.055 * np.maximum(level, 1e-8) ** (1 / 2.4) - 0.055)
        rgba = np.full((lh, lw, 4), 255, np.uint8)
        rgba[..., :3] = np.clip(shown * 255 + 0.5, 0, 255).astype(np.uint8)
        blobs.append(context.compress(astc.ASTCImage(astc.ASTCType.U8, lw, lh, 1, rgba.tobytes()), swizzle))
        if lw == 1 and lh == 1:
            break
        level = shrink(level, max(1, lw // 2), max(1, lh // 2))
    to.parent.mkdir(parents=True, exist_ok=True)
    part = to.with_suffix(f".{os.getpid()}")
    part.write_bytes(b"LTEX" + struct.pack("<5I", w, h, len(blobs), block, kind == "albedo") + b"".join(blobs))
    part.replace(to)
    return name


# MARK: meshes

def stage_path(name):
    folder = SRC / name / "simready_usd"
    found = sorted(p for p in folder.glob(f"sm_{name}*.usd*"))
    assert found, f"{name}: no root USD in {folder}"
    return found[0]


def material(shade, size):
    """One UsdPreviewSurface as the numbers and maps the kit shades with."""
    from pxr import UsdShade
    out = {"albedo": [0.5, 0.5, 0.5], "roughness": 0.5, "metallic": 0.0, "ior": 1.5, "opacity": 1.0, "scale": [1, 1]}
    surface = shade.ComputeSurfaceSource()[0]
    assert surface and surface.GetIdAttr().Get() == "UsdPreviewSurface", f"{shade.GetPath()}: not a preview surface"
    for field, key, kind in [("diffuseColor", "albedo", "albedo"), ("normal", None, "normal"),
                             ("roughness", "roughness", "orm"), ("metallic", "metallic", "orm"),
                             ("ior", "ior", None), ("opacity", "opacity", None)]:
        given = surface.GetInput(field)
        if not given:
            continue
        sources = given.GetConnectedSources()[0]
        if sources and kind:
            reader = UsdShade.Shader(sources[0].source.GetPrim())
            asset = reader.GetInput("file").Get()
            assert asset and asset.resolvedPath, f"{shade.GetPath()}: {field} names a missing texture {asset}"
            out[kind + "Map"] = pack_texture(Path(asset.resolvedPath), kind, size)
            st = reader.GetInput("st").GetConnectedSources()[0]
            mapping = UsdShade.Shader(st[0].source.GetPrim()) if st else None
            if mapping and mapping.GetIdAttr().Get() == "UsdTransform2d" and mapping.GetInput("scale"):
                out["scale"] = list(mapping.GetInput("scale").Get() or (1, 1))
        elif key and given.Get() is not None:
            value = given.Get()
            out[key] = list(value) if key == "albedo" else float(value)
    return out


def octahedral(n):
    import numpy as np
    n = n / np.maximum(np.abs(n).sum(-1, keepdims=True), 1e-9)
    fold = (1 - np.abs(n[:, [1, 0]])) * np.where(n[:, :2] >= 0, 1, -1)
    return np.round(np.clip(np.where(n[:, 2:] < 0, fold, n[:, :2]), -1, 1) * 32767).astype(np.int16)


def read(name, size):
    """Every triangle corner of the asset, y up, in metres, with its material."""
    import numpy as np
    from pxr import Usd, UsdGeom, UsdPhysics, UsdShade
    stage = Usd.Stage.Open(str(stage_path(name)))
    root = stage.GetDefaultPrim()
    metres = UsdGeom.GetStageMetersPerUnit(stage)
    z_up = UsdGeom.GetStageUpAxis(stage) == "Z"
    xforms = UsdGeom.XformCache()
    turn = np.array([[1, 0, 0], [0, 0, 1], [0, -1, 0]], float) if z_up else np.eye(3)
    parts, materials, seen, corners = [], [], {}, []

    def material_index(prim):
        bound = UsdShade.MaterialBindingAPI(prim).ComputeBoundMaterial()[0]
        key = json.dumps(material(bound, size), sort_keys=True) if bound else None
        assert key, f"{prim.GetPath()}: no material"
        if key not in seen:
            seen[key] = len(materials)
            materials.append(json.loads(key))
        return seen[key]

    for prim in Usd.PrimRange(root, Usd.TraverseInstanceProxies()):
        if not prim.IsA(UsdGeom.Mesh) or UsdGeom.Imageable(prim).ComputePurpose() not in ("default", "render") \
                or UsdGeom.Imageable(prim).ComputeVisibility() == "invisible" \
                or "bodyGlass" in str(prim.GetPath()):  # the alarm clock's, opaque: it hides the dial
            continue
        mesh = UsdGeom.Mesh(prim)
        counts = np.array(mesh.GetFaceVertexCountsAttr().Get(), np.int64)
        index = np.array(mesh.GetFaceVertexIndicesAttr().Get(), np.int64)
        points = np.array(mesh.GetPointsAttr().Get(), np.float64)
        if len(counts) == 0:
            continue
        starts = np.concatenate([[0], np.cumsum(counts)[:-1]])
        fans = counts - 2
        face = np.repeat(np.arange(len(counts)), fans)
        step = np.arange(fans.sum()) - np.repeat(np.concatenate([[0], np.cumsum(fans)[:-1]]), fans)
        tri = np.stack([starts[face], starts[face] + step + 1, starts[face] + step + 2], 1)
        if mesh.GetOrientationAttr().Get() == "leftHanded":
            tri = tri[:, ::-1]
        world = np.array(xforms.ComputeRelativeTransform(prim, root)[0], float)
        if np.linalg.det(world[:3, :3]) < 0:
            tri = tri[:, ::-1]

        def spread(values, how):
            values = np.asarray(values, float)
            return {"vertex": lambda: values[index[tri]], "varying": lambda: values[index[tri]],
                    "faceVarying": lambda: values[tri], "uniform": lambda: np.repeat(values[face][:, None], 3, 1),
                    "constant": lambda: np.broadcast_to(values[0], tri.shape + values.shape[1:])}[how]()

        p = (points @ world[:3, :3] + world[3, :3]) * metres @ turn.T
        position = p[index[tri]]
        normals = mesh.GetNormalsAttr().Get()
        flat = np.cross(position[:, 1] - position[:, 0], position[:, 2] - position[:, 0])
        if normals:
            n = spread(normals, mesh.GetNormalsInterpolation()) @ np.linalg.inv(world[:3, :3]).T @ turn.T
        else:
            smooth = np.zeros_like(p)
            for c in range(3):
                np.add.at(smooth, index[tri[:, c]], flat)
            n = smooth[index[tri]]
        n = n / np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-12)
        st = UsdGeom.PrimvarsAPI(prim).GetPrimvar("st")
        uv = spread(st.ComputeFlattened(), st.GetInterpolation()) if st and st.HasValue() else np.zeros(tri.shape + (2,))

        body = prim
        while body != root and not body.HasAPI(UsdPhysics.RigidBodyAPI):
            body = body.GetParent()
        path = str(body.GetPath())
        if path not in [x["path"] for x in parts]:
            parts.append({"path": path, "name": body.GetName()})
        part = [x["path"] for x in parts].index(path)

        by_face = np.full(len(counts), -1)
        for subset in UsdShade.MaterialBindingAPI(prim).GetMaterialBindSubsets():
            by_face[np.array(subset.GetIndicesAttr().Get(), int)] = material_index(subset.GetPrim())
        if (by_face < 0).any():
            by_face[by_face < 0] = material_index(prim)
        # Pieces: what the exploded view pulls apart. Welded by position, so a
        # seam in the UVs does not split a bolt in two.
        corners.append((position, n, uv, np.full(len(tri), part), by_face[face]))
    joined = [np.concatenate(c) for c in zip(*corners)]
    label = next((a.Get() for a in root.GetAttributes()
                  if a.GetName().startswith("semantics:labels:wikidata_class")), None)
    mass, density = 0.0, 0.0
    grip = []
    for prim in stage.Traverse():
        if prim.HasAPI(UsdPhysics.MassAPI):
            mass += UsdPhysics.MassAPI(prim).GetMassAttr().Get() or 0
        if prim.HasAPI(UsdPhysics.MaterialAPI):
            m = UsdPhysics.MaterialAPI(prim)
            grip.append((m.GetDynamicFrictionAttr().Get() or 0.5, m.GetRestitutionAttr().Get() or 0.0,
                         m.GetDensityAttr().Get() or 1000.0))
    grip = grip or [(0.5, 0.05, 1000.0)]
    facts = {"label": " ".join(label) if label else name, "mass": mass,
             "friction": sum(g[0] for g in grip) / len(grip), "restitution": sum(g[1] for g in grip) / len(grip),
             "density": sum(g[2] for g in grip) / len(grip)}
    return joined, parts, materials, facts


CUBE = "toys_rubiksCube_a01"


def solved(position, uv, part):
    """NVIDIA's cube with its stickers moved so that it is solved.

    It comes scrambled in a way no cube can be (red and orange share a corner)
    with one sticker blank, so it could never turn its way home. Every sticker is
    one flat patch of the texture, all the same size: give each face nine patches
    of its own colour, all of them NVIDIA's.
    """
    import numpy as np
    from PIL import Image
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    image = np.asarray(Image.open(SRC / CUBE / "simready_usd/Textures/RubikCube_Color.png").convert("RGB"), float)
    paint = {"white": (205, 205, 205), "yellow": (137, 133, 25), "green": (30, 130, 38), "blue": (28, 42, 140),
             "red": (179, 31, 31), "orange": (145, 101, 32), "none": (18, 18, 18)}
    faces = {(1, 1): "white", (1, -1): "yellow", (2, 1): "green", (2, -1): "blue", (0, 1): "red", (0, -1): "orange"}
    flat = position.reshape(-1, 3)
    middle, half = (flat.min(0) + flat.max(0)) / 2, (flat.max(0) - flat.min(0)) / 2
    normal = np.cross(position[:, 1] - position[:, 0], position[:, 2] - position[:, 0])
    area = np.linalg.norm(normal, axis=1)
    normal /= np.maximum(area, 1e-20)[:, None]
    _, corner = np.unique(np.round(uv.reshape(-1, 2) * 1e5).astype(np.int64), axis=0, return_inverse=True)
    corner = corner.reshape(-1, 3)
    stickers, donors = [], {}
    for (axis, side), wanted in faces.items():
        across = [a for a in range(3) if a != axis]
        outside = (normal[:, axis] * side > 0.9) & ((position.mean(1) - middle)[:, axis] * side > half[axis] * 0.93)
        for p in np.unique(part[outside]):
            pick = np.flatnonzero(outside & (part == p))
            c = corner[pick]
            edges = np.concatenate([c[:, :2], c[:, 1:]])
            _, label = connected_components(coo_matrix((np.ones(len(edges)), (edges[:, 0], edges[:, 1])),
                                                       shape=(corner.max() + 1,) * 2), directed=False)
            island = label[c[:, 0]]
            pick = pick[island == max(set(island), key=lambda i: area[pick[island == i]].sum())]
            own = position[part == p].reshape(-1, 3)
            local = position[pick].reshape(-1, 3)[:, across] - ((own.min(0) + own.max(0)) / 2)[across]
            local = np.c_[local, np.ones(len(local))]
            fit = np.linalg.lstsq(local, uv[pick].reshape(-1, 2), rcond=None)[0]
            assert np.abs(local @ fit - uv[pick].reshape(-1, 2)).max() < 1e-3, f"{CUBE}: a sticker is not one flat patch"
            u, v = fit[2]
            seen = image[int((1 - v) % 1 * image.shape[0]), int(u % 1 * image.shape[1])]
            color = min(paint, key=lambda k: np.abs(seen - paint[k]).sum())
            donors.setdefault(color, []).append(fit)
            stickers.append((wanted, pick, local))
    assert len(stickers) == 54, f"{CUBE}: {len(stickers)} stickers"
    uv, used = uv.copy(), {}
    for wanted, pick, local in stickers:
        n = used[wanted] = used.get(wanted, -1) + 1
        uv[pick] = (local @ donors[wanted][n % len(donors[wanted])]).reshape(-1, 3, 2)
    return uv


def convert(name):
    import meshoptimizer as mo
    import numpy as np
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    group = cast()[name]
    (position, normal, uv, part, mat), parts, materials, facts = read(name, group["texture"])
    if name == CUBE:
        uv = solved(position, uv, part)
    lo, hi = position.reshape(-1, 3).min(0), position.reshape(-1, 3).max(0)
    # Standing on y = 0, over the origin.
    position = position - [(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2]
    extent = float(np.linalg.norm(hi - lo))

    _, welded = np.unique(np.round(position.reshape(-1, 3) / extent * 1e6).astype(np.int64), axis=0, return_inverse=True)
    w = welded.reshape(-1, 3)
    edges = np.concatenate([w[:, :2], w[:, 1:]])
    _, label = connected_components(coo_matrix((np.ones(len(edges), np.uint8), (edges[:, 0], edges[:, 1])),
                                               shape=(w.max() + 1,) * 2), directed=False)
    piece = np.unique(label[w[:, 0]], return_inverse=True)[1]
    pieces = int(piece.max()) + 1
    assert pieces < 65536, f"{name}: {pieces} pieces"
    centres = np.zeros((pieces, 4), np.float32)
    flat = position.reshape(-1, 3)
    low, high = np.full((pieces, 3), np.inf), np.full((pieces, 3), -np.inf)
    np.minimum.at(low, np.repeat(piece, 3), flat)
    np.maximum.at(high, np.repeat(piece, 3), flat)
    centres[:, :3] = (low + high) / 2
    centres[:, 3] = np.linalg.norm(high - low, axis=1) / 2

    layout = np.dtype([("p", "<f4", 3), ("n", "<i2", 2), ("uv", "<f4", 2), ("piece", "<u2"), ("part", "<u2")])
    assert layout.itemsize == 28
    vertices, indices, draws, total, before = [], [], [], 0, len(position)
    for p in range(len(parts)):
        for m in range(len(materials)):
            pick = np.flatnonzero((part == p) & (mat == m))
            if len(pick) == 0:
                continue
            v = np.zeros(len(pick) * 3, layout)
            v["p"] = position[pick].reshape(-1, 3)
            v["n"] = octahedral(normal[pick].reshape(-1, 3))
            v["uv"] = uv[pick].reshape(-1, 2) * [1, -1] + [0, 1]
            v["piece"] = np.repeat(piece[pick], 3)
            v["part"] = p
            unique, index = np.unique(v, return_inverse=True)
            index = index.reshape(-1).astype(np.uint32)
            shape = np.ascontiguousarray(unique["p"], np.float32)
            result = np.zeros_like(index)
            scale = mo.simplify_scale(shape)
            count = mo.simplify(result, index, shape, target_index_count=3,
                                target_error=min(1.0, group["error"] * extent / max(scale, 1e-9)),
                                options=mo.SIMPLIFY_LOCK_BORDER)
            index = result[:count].copy()
            if count == 0:
                continue
            fast = np.zeros_like(index)
            mo.optimize_vertex_cache(fast, index, vertex_count=len(unique))
            used, index = np.unique(fast, return_inverse=True)
            unique = unique[used]
            draws.append({"part": p, "material": m, "first": sum(map(len, indices)), "count": len(index)})
            indices.append((index.reshape(-1) + total).astype("<u4"))
            vertices.append(unique)
            total += len(unique)
    vertices, indices = np.concatenate(vertices), np.concatenate(indices)
    for p, item in enumerate(parts):
        q = position[part == p].reshape(-1, 3)
        item["center"] = [float(x) for x in (q.min(0) + q.max(0)) / 2]
        item["size"] = [float(x) for x in q.max(0) - q.min(0)]
        del item["path"]
    head = {"name": name, **facts, "size": [float(x) for x in hi - lo], "vertices": total, "indices": len(indices),
            "pieces": pieces, "parts": parts, "materials": materials, "draws": draws}
    text = json.dumps(head).encode()
    text += b" " * (-(12 + len(text)) % 16)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"{name}.simr").write_bytes(b"SIMR" + struct.pack("<II", VERSION, len(text)) + text
                                       + vertices.tobytes() + indices.tobytes() + centres.tobytes())
    return (f"OK    {name:44} {before:>8,} -> {len(indices) // 3:>7,} triangles  {len(parts):>3} parts {pieces:>5} pieces "
            f"{len(materials):>2} materials  {facts['mass'] * 1000:8.0f} g  {'x'.join(f'{x * 100:.1f}' for x in hi - lo)} cm")


def convert_all(names):
    everything = cast()
    names = names or list(everything)
    failed = 0
    # Heaviest last to leave: start the engines first.
    names.sort(key=lambda n: -sum(s for _, s in listing(n)))
    with cf.ProcessPoolExecutor(max(2, (os.cpu_count() or 4) - 2)) as pool:
        for name, job in [(n, pool.submit(convert, n)) for n in names]:
            try:
                print(job.result(), flush=True)
            except Exception as error:  # reported by name, and fails the run below
                failed += 1
                print(f"FAIL  {name}: {type(error).__name__}: {error}", flush=True)
    # What each set holds, for the looks that draw from one.
    (OUT / "cast.json").write_text(json.dumps({k: v["assets"] for k, v in CATALOG["sets"].items()}))
    if failed:
        sys.exit(f"{failed} of {len(names)} assets did not convert")
    if set(names) == set(everything):
        prune(everything)


def prune(wanted):
    """Takes out what an earlier catalogue packed and this one does not list."""
    maps = set()
    for path in OUT.glob("*.simr"):
        if path.stem not in wanted:
            path.unlink()
            continue
        with path.open("rb") as file:
            size = struct.unpack("<4sII", file.read(12))[2]
            for m in json.loads(file.read(size))["materials"]:
                maps |= {v for k, v in m.items() if k.endswith("Map")}
    for path in (OUT / "textures").glob("*.ltex"):
        if path.stem not in maps:
            path.unlink()


# MARK: bake

RATE = 60           # frames a second kept
REST = 10.0         # seconds the pile is left alone, from the last one falling
LEAVE = 9.0         # seconds over which they let go of the floor
CLEAR = 7.0         # and the time the last of them has to rise out of view


def load(name):
    import numpy as np
    data = (OUT / f"{name}.simr").read_bytes()
    size = struct.unpack_from("<I", data, 8)[0]
    head = json.loads(data[12:12 + size])
    v = np.frombuffer(data, np.uint8, head["vertices"] * 28, 12 + size).reshape(-1, 28)[:, :12].copy().view("<f4")
    i = np.frombuffer(data, "<u4", head["indices"], 12 + size + head["vertices"] * 28).reshape(-1, 3)
    return head, v, i


def shell_file(name, most):
    """Named for what the asset holds, so a changed one is worked out again."""
    digest = hashlib.sha256((OUT / f"{name}.simr").read_bytes()).hexdigest()[:12]
    return OUT / "hulls" / f"{name}.{most}.{digest}.npz"


def hulls(job):
    """Convex pieces to collide with, kept beside the asset."""
    import numpy as np
    from scipy.spatial import ConvexHull
    name, most = job
    kept = shell_file(name, most)
    if kept.exists():
        return name
    _, v, i = load(name)
    if most <= 1:
        found = [v]
    else:
        import coacd
        coacd.set_log_level("error")
        found = [p[0] for p in coacd.run_coacd(coacd.Mesh(v.astype(float), i.astype(np.int32)), threshold=0.08,
                                               max_convex_hull=most, preprocess_resolution=30, resolution=1000,
                                               mcts_iterations=60, seed=0)]
    shells = []
    k = np.arange(300) + 0.5
    y, a = 1 - 2 * k / 300, k * math.pi * (3 - math.sqrt(5))
    ways = np.stack([np.cos(a) * np.sqrt(1 - y * y), y, np.sin(a) * np.sqrt(1 - y * y)])
    for points in found:
        points = np.asarray(points, float)
        # The farthest points in every direction are the hull, near enough.
        points = np.unique(np.round(points[np.unique((points @ ways).argmax(0))], 5), axis=0)
        corners = points[ConvexHull(points, qhull_options="QJ").vertices]
        # A few dozen corners roll like a few thousand.
        while len(corners) > 48:
            near = np.linalg.norm(corners[:, None] - corners[None], axis=-1) + np.eye(len(corners)) * 9
            corners = np.delete(corners, np.unravel_index(near.argmin(), near.shape)[0], axis=0)
        shells.append(corners)
    kept.parent.mkdir(parents=True, exist_ok=True)
    np.savez(kept, *shells)
    return name


def bake(spill):
    import mujoco
    import numpy as np
    plan = SPILLS[spill]
    rng = np.random.default_rng(plan["seed"])
    names = [n for s in plan["sets"] for n in CATALOG["sets"][s]["assets"]]
    count = plan["count"]
    # Every object once before any comes twice.
    order = np.concatenate([rng.permutation(len(names)) for _ in range(count // len(names) + 1)])[:count]
    heads = [load(n)[0] for n in names]
    spec = mujoco.MjSpec()
    spec.option.gravity = [0, -9.81, 0]
    # At 4 ms, or with the pyramidal cone, resting marbles are flung out of the pile.
    spec.option.timestep = 0.002
    spec.option.cone = mujoco.mjtCone.mjCONE_ELLIPTIC
    spec.option.integrator = mujoco.mjtIntegrator.mjINT_IMPLICITFAST
    spec.option.iterations = 30
    spec.memory = 1 << 30
    floor = spec.worldbody.add_geom(type=mujoco.mjtGeom.mjGEOM_PLANE, size=[9, 9, 1], quat=[0.70710678, -0.70710678, 0, 0])
    floor.friction = [0.6, 0.005, 0.0004]
    shells = []
    if plan["hulls"]:
        for n in names:
            kept = np.load(shell_file(n, plan["hulls"]))
            shells.append(len(kept.files))
            for k, key in enumerate(kept.files):
                spec.add_mesh(name=f"{n}.{k}", uservert=kept[key].reshape(-1),
                              inertia=mujoco.mjtMeshInertia.mjMESH_INERTIA_CONVEX)
    for b, a in enumerate(order):
        body = spec.worldbody.add_body(name=f"b{b}", pos=[b % 20 * 2.0, 40, b // 20 * 2.0])
        body.add_freejoint()
        head = heads[a]
        shared = dict(friction=[max(0.25, head["friction"]), 0.004, 0.0004], condim=6 if not plan["hulls"] else 4,
                      density=min(3000.0, head["density"]), solref=[0.012, 1.0 - 0.6 * min(1, head["restitution"] * 2)])
        if plan["hulls"]:
            for k in range(shells[a]):
                body.add_geom(type=mujoco.mjtGeom.mjGEOM_MESH, meshname=f"{names[a]}.{k}", **shared)
        else:
            r = head["size"][1] / 2
            body.add_geom(type=mujoco.mjtGeom.mjGEOM_SPHERE, size=[r, 0, 0], pos=[0, r, 0], **shared)
    model = spec.compile()
    data = mujoco.MjData(model)
    parked = data.qpos.reshape(-1, 7).copy()
    drop = (np.arange(count) + rng.uniform(0, 1, count)) / count * plan["pour"]
    spread = plan["spread"]
    turn = rng.normal(size=(count, 4))
    turn /= np.linalg.norm(turn, axis=1, keepdims=True)
    spin = rng.normal(size=(count, 3)) * 2.0
    lift_from = plan["pour"] + REST
    length = lift_from + LEAVE + CLEAR
    frames = int(length * RATE)
    masses = model.body_mass[1:]
    size = np.array([max(heads[a]["size"]) for a in order])
    twist = rng.normal(size=(count, 3))
    leave = None
    kept = np.zeros((frames, count, 7), np.float32)
    held = np.ones(count, bool)
    pull = np.array([plan["pull"] * 0.4, 0, plan["pull"]])
    steps = round(1 / RATE / model.opt.timestep)
    model.opt.timestep = 1 / RATE / steps
    for f in range(frames):
        now = f / RATE
        q, v = data.qpos.reshape(-1, 7), data.qvel.reshape(-1, 6)
        for b in np.flatnonzero(held & (drop <= now)):
            # Nothing appears inside something else: that is an explosion.
            angle, reach = rng.uniform(0, 2 * np.pi, 60), np.sqrt(rng.uniform(0, 1, 60)) * spread
            spots = np.stack([np.cos(angle) * reach * 1.7, np.full(60, plan["height"]), np.sin(angle) * reach], 1)
            room = np.linalg.norm(spots[:, None] - q[None, ~held, :3], axis=-1) > (size[b] + size[~held]) * 0.62
            clear = np.flatnonzero(room.all(1))
            if not len(clear):
                break
            held[b] = False
            q[b, :3], q[b, 3:] = spots[clear[0]], turn[b]
            v[b, :3], v[b, 3:] = [0, -1.5, 0], spin[b]
        if leave is None and now >= lift_from:
            # The top of the pile goes first, so nothing is lifted by its neighbour.
            rank = np.argsort(np.argsort(-data.xipos[1:, 1] + rng.uniform(0, 0.04, count)))
            leave = lift_from + LEAVE * (rank / count) ** 0.8
        force = data.xfrc_applied[1:]
        force[:] = 0
        force[:, :3] = -data.xipos[1:] * pull * masses[:, None]
        if leave is not None:
            free = now >= leave
            ease = np.clip((now - leave) / 1.5, 0, 1)[:, None]
            up = masses[:, None] * (9.81 * np.minimum(1, ease * 3) * [0, 1, 0] + ease * [0, 0.55, 0]
                                    - 0.9 * ease * v[:, :3])
            force[free, :3] = up[free]
            # Each drifts into a slow turn of its own. A drag torque stiff enough
            # to see on a hammer is far too stiff for a screwdriver's long axis.
            v[free, 3:] += (twist * 0.5 - v[:, 3:])[free] * 0.02 * ease[free]
        for _ in range(steps):
            q[held] = parked[held]
            v[held] = 0
            mujoco.mj_step(model, data)
            assert not any(w.number for w in data.warning), f"{spill}: the simulation blew up at {now:.2f} s"
        kept[f] = data.qpos.reshape(-1, 7)
        kept[f, held, 1] = 1e6
    bound = [2.5, 2.5, 2.5]
    middle = np.array([0, 2.3, 0])
    assert not held.any(), f"{spill}: {held.sum()} never found room to fall"
    place = (kept[..., :3] - middle) / bound * 0.5 + 0.5
    gone = (place <= 0).any(-1) | (place >= 1).any(-1)
    words = np.zeros((frames, count, 7), "<u2")
    words[..., :3] = np.clip(place * 65534, 0, 65534)
    words[gone, :3] = 65535
    # The same turn as the frame before, never its negative: the player blends.
    quats = kept[..., 3:].copy()
    for f in range(1, frames):
        flip = (quats[f] * quats[f - 1]).sum(-1) < 0
        quats[f, flip] *= -1
    words[..., 3:] = np.round(quats * 32767).astype("<i2").view("<u2")
    settled = kept[int((plan["pour"] + 5) * RATE), :, :3]
    head = {"name": spill, "rate": RATE, "frames": frames, "count": count, "assets": names, "bodies": order.tolist(),
            "middle": middle.tolist(), "bound": bound, "pour": plan["pour"], "lift": lift_from,
            "pile": np.percentile(np.abs(settled), 92, axis=0).tolist()}
    text = json.dumps(head).encode()
    text += b" " * (-(12 + len(text)) % 16)
    (OUT / f"{spill}.simt").write_bytes(b"SIMT" + struct.pack("<II", VERSION, len(text)) + text + words.tobytes())
    speed = np.linalg.norm(np.diff(kept[int((lift_from - 2) * RATE):int(lift_from * RATE), :, :3], axis=0), axis=-1).max() * RATE
    assert speed < 0.08, f"{spill}: something still moves at {speed * 1000:.0f} mm/s when it should lie still"
    return (f"OK    {spill:10} {count} bodies {frames} frames  pile {'x'.join(f'{x * 100:.0f}' for x in head['pile'])} cm "
            f" fastest at rest {speed * 1000:.1f} mm/s  lowest {settled[:, 1].min() * 1000:.1f} mm")


def bake_all(names):
    names = names or list(SPILLS)
    with cf.ProcessPoolExecutor(max(2, (os.cpu_count() or 4) - 2)) as pool:
        wanted = [(n, SPILLS[s]["hulls"]) for s in names if SPILLS[s]["hulls"]
                  for g in SPILLS[s]["sets"] for n in CATALOG["sets"][g]["assets"]]
        list(pool.map(hulls, wanted))
        for line in pool.map(bake, names):
            print(line, flush=True)


# MARK: main

def main(args):
    mode, names = (args[0] if args else "all"), args[1:]
    if mode in ("fetch", "all"):
        fetch()
    if mode in ("convert", "all"):
        convert_all(names if mode == "convert" else [])
    if mode in ("bake", "all"):
        bake_all(names if mode == "bake" else [])
    if mode not in ("fetch", "convert", "bake", "all"):
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
