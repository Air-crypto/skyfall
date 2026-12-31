"""Prepare optional, local text-to-point-cloud weights. Requires NumPy.

Run manually, never from the app. Review the SDXS, TripoSR, Depth Anything and CLIP
terms in docs/visuals.md before use. Only a fixed set of public model files
can be fetched, and only pinned numeric tensors are read. No pickle
deserialization, training code or model-provided Python is run.
"""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import zipfile

import numpy as np

CLIP = ("https://huggingface.co/openai/clip-vit-large-patch14/resolve/"
        "32bd64288804d66eefd0ccbe215aa642df71cc41/")
SDXS = ("https://huggingface.co/IDKiro/sdxs-512-dreamshaper/resolve/"
        "76f720262bb051da75666b22c902a78c8e16c763/")
TRIPO = ("https://huggingface.co/stabilityai/TripoSR/resolve/"
         "5b521936b01fbe1890f6f9baed0254ab6351c04a/model.ckpt")
DEPTH = ("https://huggingface.co/depth-anything/Depth-Anything-V2-Small-hf/resolve/"
         "5426e4f0f36572d16453bbda7a8389317b1bef99/model.safetensors")
# CLIP's text tower occupies the prefix of its checkpoint.
SOURCES = {
    "depth.safetensors": (DEPTH, 99_173_660,
                         "3152477ce0d8d6978d76b995120de97cb5b928701fd0f817769f59e249a16b70"),
    "tokens.json": (CLIP + "tokenizer.json", 2_224_003,
                    "a83e0809aa4c3af7208b2df632a7a69668c6d48775b3c3fe4e1b1199d1f8b8f4"),
    "text.bin": (CLIP + "model.safetensors", 494_675_748,
                 "1016e4fbf07f6245cdf9081d17cae57bf41416788c0874f489c99bc920f274b4"),
    "unet.safetensors": (SDXS + "unet/diffusion_pytorch_model.safetensors", 1_263_018_648,
                         "a9cb7932239b22d318f20d80c0062be5f06c9e96b620d3719db49b31f23927cf"),
    "vae.safetensors": (SDXS + "vae/diffusion_pytorch_model.safetensors", 9_793_292,
                        "d7956d561b1efbd861ad9b03fd8f01510f9e87eddc07bdfd20837009433f6ee5"),
    "tripo.ckpt": (TRIPO, 1_677_246_742,
                   "429e2c6b22a0923967459de24d67f05962b235f79cde6b032aa7ed2ffcd970ee"),
}
OUTPUT = "adb3987a2f93c04ffebac3f5a69f4352825bbea1159115576f5976053260df46"
NAME = "sculpture-1.bin"


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(directory):
    for name, (url, length, digest) in SOURCES.items():
        path = directory / name
        print("Fetching", name, flush=True)
        parts = ["--range", "0-" + str(length - 1)] if name == "text.bin" else []
        subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir",
                        "=https", "--connect-timeout", "15", "--max-time", "600", "--retry", "2",
                        "--max-filesize", str(length), *parts, "-o", path, url], check=True)
        if sha(path) != digest:
            raise ValueError("unexpected public model data for " + name)


def vocabulary(path, out):
    model = json.loads(path.read_bytes())["model"]
    vocab = model["vocab"]
    # CLIP's reversible byte alphabet. Pack integer pairs only, no strings.
    alphabet = list(range(33, 127)) + list(range(161, 173)) + list(range(174, 256))
    alphabet += [i for i in range(256) if i not in alphabet]
    out.write(struct.pack("<256H", *(alphabet.index(i) for i in range(256))))
    for index, merge in enumerate(model["merges"]):
        left, right = merge.split(" ")
        if vocab[left + right] != 512 + index:
            raise ValueError("unexpected BPE rank")
        out.write(struct.pack("<HH", vocab[left], vocab[right]))


def tensors(source, prefix=""):
    with source.open("rb") as f:
        size = struct.unpack("<Q", f.read(8))[0]
        header = json.loads(f.read(size))
    mapped = np.memmap(source, mode="r", dtype="u1")

    def read(k):
        spec = header[prefix + k]
        a, b = spec["data_offsets"]
        if spec["dtype"] != "F32":
            raise ValueError("unexpected scalar type")
        return mapped[8 + size + a:8 + size + b].view("<f4").reshape(spec["shape"])

    return read


def pair(read, name, write, bias=True):
    w = read(name + ".weight")
    # Matrix multiplication in (in, out) order, convolutions in HWIO.
    if w.ndim == 4:
        write(w.transpose(2, 3, 1, 0))
    else:
        write(w.T)
    if bias:
        write(read(name + ".bias"))
    else:
        write(zeros=w.shape[0])


def pack_text(directory, write):
    read = tensors(directory / "text.bin", "text_model.")
    write(read("embeddings.token_embedding.weight"))
    write(read("embeddings.position_embedding.weight"))
    for i in range(12):
        k = f"encoder.layers.{i}."
        pair(read, k + "layer_norm1", write)
        for suffix in (".weight", ".bias"):
            write(*(read(k + "self_attn." + c + "_proj" + suffix).T for c in "qkv"))
        pair(read, k + "self_attn.out_proj", write)
        pair(read, k + "layer_norm2", write)
        pair(read, k + "mlp.fc1", write)
        pair(read, k + "mlp.fc2", write)
    pair(read, "final_layer_norm", write)


def pack_view(directory, write):
    read = tensors(directory / "unet.safetensors")

    def emit(k):
        pair(read, k, write)

    def residual(k):
        for suffix in ("norm1", "conv1", "time_emb_proj", "norm2", "conv2"):
            emit(k + "." + suffix)
        if read(k + ".norm1.weight").size != read(k + ".norm2.weight").size:
            emit(k + ".conv_shortcut")

    def attention(k):
        emit(k + ".norm")
        emit(k + ".proj_in")
        block = k + ".transformer_blocks.0"
        for n in ("1", "2"):
            emit(block + ".norm" + n)
            op = block + ".attn" + n
            for c in "qkv":
                write(read(op + ".to_" + c + ".weight").T)
            emit(op + ".to_out.0")
        for suffix in ("norm3", "ff.net.0.proj", "ff.net.2"):
            emit(block + "." + suffix)
        emit(k + ".proj_out")

    # A fixed seed keeps the same subject recognizable between corrections.
    write(seed=True)
    emit("time_embedding.linear_1")
    emit("time_embedding.linear_2")
    emit("conv_in")
    for i in range(3):
        p = f"down_blocks.{i}"
        residual(p + ".resnets.0")
        if i:
            attention(p + ".attentions.0")
        if i < 2:
            emit(p + ".downsamplers.0.conv")
    for i in range(3):
        p = f"up_blocks.{i}"
        for j in range(2):
            residual(p + ".resnets." + str(j))
            if i < 2:
                attention(p + ".attentions." + str(j))
        if i < 2:
            emit(p + ".upsamplers.0.conv")
    emit("conv_norm_out")
    emit("conv_out")

    read = tensors(directory / "vae.safetensors")
    for i in range(19):
        name = f"decoder.layers.{i}"
        if i in (0, 6, 11, 16, 18):
            pair(read, name, write, i in (0, 18))
        elif i not in (1, 5, 10, 15):
            for j in (0, 2, 4):
                emit(name + ".conv." + str(j))


def pack_volume(checkpoint, write):
    # TripoSR. Storage numbers and shapes are fixed by the pinned SHA.
    # Deliberately never read or deserialize data.pkl.
    mapped = np.memmap(checkpoint.filename, mode="r", dtype="u1")

    def tensor(i, *shape):
        entry = checkpoint.getinfo("model/data/" + str(i))
        if entry.compress_type != zipfile.ZIP_STORED or entry.file_size != int(np.prod(shape))*4:
            raise ValueError("unexpected storage")
        start = entry.header_offset + 30 + sum(struct.unpack_from("<HH", mapped, entry.header_offset + 26))
        return mapped[start:start + entry.file_size].view("<f4").reshape(shape)

    def affine(i, cols, rows):
        write(tensor(i, rows, cols).T)
        write(tensor(i + 1, rows))

    def norm(i, width):
        write(tensor(i, width))
        write(tensor(i + 1, width))

    # DINO ViT-B/16, including all patch tokens.
    write(tensor(2, 768, 3, 16, 16).transpose(2, 3, 1, 0))
    write(tensor(3, 768))
    write(tensor(0, 768))
    write(tensor(1, 197, 768))
    for k in range(4, 196, 16):
        norm(k + 12, 768)
        write(*(tensor(k + j, 768, 768).T for j in (0, 2, 4)))
        write(*(tensor(k + j, 768) for j in (1, 3, 5)))
        affine(k + 6, 768, 768)
        norm(k + 14, 768)
        affine(k + 8, 768, 3072)
        affine(k + 10, 3072, 768)
    norm(196, 768)

    # Three planes in [XY, XZ, YZ] order, followed by the transformer,
    # sub-pixel upsampler and implicit density/colour MLP.
    write(tensor(200, 3, 1024, 32, 32).transpose(0, 2, 3, 1))
    norm(201, 1024)
    affine(203, 1024, 1024)
    for k in range(205, 525, 20):
        for offset, context in ((k, 1024), (k + 7, 768)):
            norm(offset, 1024)
            write(tensor(offset + 2, 1024, 1024).T)
            for j in (3, 4):
                write(tensor(offset + j, 1024, context).T)
            affine(offset + 5, 1024, 1024)
        norm(k + 14, 1024)
        affine(k + 16, 1024, 8192)
        affine(k + 18, 4096, 1024)
    affine(525, 1024, 1024)
    write(tensor(527, 1024, 40, 2, 2).transpose(0, 2, 3, 1))
    write(tensor(528, 40), copies=4)
    affine(529, 120, 64)
    for k in range(531, 547, 2):
        affine(k, 64, 64)
    affine(547, 64, 4)


def pack_depth(directory, write):
    """Depth Anything V2 Small. Its first surface is ready during the
    heavier all-sides reconstruction. No RGB frames leave the helper."""
    read = tensors(directory / "depth.safetensors")
    pair(read, "backbone.embeddings.patch_embeddings.projection", write)
    write(read("backbone.embeddings.cls_token"))
    write(read("backbone.embeddings.position_embeddings"))
    for i in range(12):
        k = f"backbone.encoder.layer.{i}."
        pair(read, k + "norm1", write)
        for suffix in (".weight", ".bias"):
            write(*(read(k + "attention.attention." + c + suffix).T for c in ("query", "key", "value")))
        pair(read, k + "attention.output.dense", write)
        write(read(k + "layer_scale1.lambda1"))
        pair(read, k + "norm2", write)
        pair(read, k + "mlp.fc1", write)
        pair(read, k + "mlp.fc2", write)
        write(read(k + "layer_scale2.lambda1"))
        if (i + 1) % 3 == 0:
            pair(read, "backbone.layernorm", write)
    for i in range(4):
        p = f"neck.reassemble_stage.layers.{i}."
        pair(read, p + "projection", write)
        if i < 2:
            w = read(p + "resize.weight")
            write(w.transpose(0, 2, 3, 1))
            write(read(p + "resize.bias"), copies=w.shape[2]**2)
        elif i == 3:
            pair(read, p + "resize", write)
        pair(read, f"neck.convs.{i}", write, False)
    for i in range(4):
        p = f"neck.fusion_stage.layers.{i}."
        for j in ([1, 2] if i else [2]):
            for k in (1, 2):
                pair(read, p + f"residual_layer{j}.convolution{k}", write)
        pair(read, p + "projection", write)
    for i in (1, 2, 3):
        pair(read, f"head.conv{i}", write)


def pack(directory, target, recipe=None):
    for name, (_, length, digest) in SOURCES.items():
        path = directory / name
        if path.stat().st_size != length or sha(path) != digest:
            raise ValueError("unexpected input " + name)
    # Numeric offsets and strides for the native installer. No model data
    # goes into the recipe. Its only literal tensor is our fixed noise seed.
    sources = {k:dict(name=k, url=v[0], bytes=v[1], sha256=v[2], blocks=[]) for k,v in SOURCES.items()}
    order = ["tokens.json", "text.bin", "unet.safetensors", "vae.safetensors", "tripo.ckpt", "depth.safetensors"]
    with target.open("xb") as out, zipfile.ZipFile(directory / "tripo.ckpt") as volume:
        current = 0

        def write(*arrays, copies=1, zeros=0, seed=False):
            nonlocal current
            if seed:
                noise = np.random.Generator(np.random.PCG64(42)).standard_normal((1, 48, 48, 4))
                raw = np.ascontiguousarray(noise, dtype="<f2").tobytes()
                sources["unet.safetensors"]["seed"] = base64.b64encode(raw).decode("ascii")
                out.write(raw)
                return
            if zeros:
                sources[order[current]]["blocks"].append(dict(shape=[zeros], strides=[1], offsets=[]))
                out.write(bytes(zeros*2))
                return
            a = arrays[0]
            index = order.index(Path(a.filename).name)
            if not current <= index <= current+1:
                raise ValueError("source order changed")
            current = index
            offsets = []
            for arr in arrays:
                if arr.filename != a.filename or arr.strides != a.strides or arr.shape != a.shape:
                    raise ValueError("incompatible concatenation")
                base = arr
                while isinstance(base.base, np.ndarray):
                    base = base.base
                offsets.append(int(arr.ctypes.data - base.ctypes.data + base.offset))
            block = dict(shape=list(a.shape), strides=[s//4 for s in a.strides], offsets=offsets*copies)
            sources[order[current]]["blocks"].append(block)
            values = np.concatenate(arrays, axis=-1) if len(arrays)>1 else a
            out.write(np.ascontiguousarray(values, dtype="<f2").tobytes()*copies)

        vocabulary(directory / "tokens.json", out)
        pack_text(directory, write)
        pack_view(directory, write)
        pack_volume(volume, write)
        pack_depth(directory, write)
    if recipe is not None:
        if sha(target) != OUTPUT:
            raise ValueError("pack changed, refusing to export recipe")
        with recipe.open("w") as f:
            def compact(obj):
                return json.dumps(obj, separators=(",", ":"))
            f.write("[\n")
            for index, name in enumerate(order):
                source = sources[name]
                blocks = source.pop("blocks")
                if index:
                    f.write(",\n")
                f.write(compact(source)[:-1] + ',"blocks":[\n')
                f.write(",\n".join("  " + compact(block) for block in blocks))
                f.write("\n]}")
            f.write("\n]\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inputs", type=Path, help="use already downloaded files without networking")
    parser.add_argument("--recipe", type=Path, help="regenerate the app's pinned numeric layout with a new pack")
    parser.add_argument("--output", type=Path, default=Path.home() / "Library/Application Support/Skyfall/models")
    args = parser.parse_args()
    os.umask(0o077)
    args.output.mkdir(parents=True, exist_ok=True)
    dest = args.output / NAME
    if dest.exists():
        if sha(dest) != OUTPUT:
            raise ValueError("destination holds a different file")
        print("Already prepared", NAME)
        return
    with tempfile.TemporaryDirectory(dir=args.output) as tmp:
        directory = Path(tmp)
        if args.inputs is None:
            fetch(directory)
        target = directory / NAME
        pack(args.inputs or directory, target, args.recipe)
        if sha(target) != OUTPUT:
            raise ValueError("unexpected converted model")
        os.link(target, dest)
    print("Verified and installed", NAME)


if __name__ == "__main__":
    main()
