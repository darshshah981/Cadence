#!/usr/bin/env python3
"""Build a local, optional full-context Turbo encoder. No network or audio access."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


BASE = Path.home() / "Library/Application Support/Cadence/WhisperKit"
SOURCE = BASE / "models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_626MB"
CACHE = BASE / "Optimizations/large-v3-turbo-q256-s8-v1"
ENCODER = "AudioEncoder.mlmodelc"
WEIGHTS = "weights/weight.bin"
ORIGINAL = {
    "metadata.json": "a87a3375afe79e88e27af30247e234e706b98679dedfd1b021a74f7ee108c669",
    "model.mil": "3cec2580fb07b12a88087f0e1586c6ba2982980eb36499561e1ffca2b0950442",
    WEIGHTS: "e4740fa28ed65907af754af893dfce98473fafb84dd8d718ad346985fe7678c1",
    "coremldata.bin": "ffa9eb76e8e9d9be75a4d527e5249e61d67fd43081c5aa110fd24efa6c8c5ea3",
}
GRAPH_DIGEST = "23c1d613f2087fa39dabd55f115e649f6b159a9ca0673a85c900476cda21dd53"


def verify(folder, expected):
    for name, digest in expected.items():
        path = folder / name
        if not path.is_file() or path.resolve() != path:
            raise ValueError(f"Missing or linked {name}.")
        with path.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                raise ValueError(f"Unrecognized {name}. Nothing was installed.")


def tiled_spec(lines):
    # The pinned download includes compiled MIL, not an .mlpackage. Reconstruct
    # just this fixed Core ML 6 graph. Never interpret arbitrary model code.
    import numpy as np
    from coremltools.proto import MIL_pb2 as mil, Model_pb2 as model, FeatureTypes_pb2 as features
    from coremltools.converters.mil.backend.mil.helper import create_scalar_value, create_tensor_value

    kinds = {"fp16": mil.FLOAT16, "int32": mil.INT32, "uint8": mil.UINT8,
             "uint32": mil.UINT32, "string": mil.STRING, "bool": mil.BOOL}
    types = {"fp16": np.float16, "int32": np.int32, "bool": np.bool_,
             "uint8": np.uint8, "uint32": np.uint32}
    tensor = r"tensor<(\w+), \[([\d ,]*)\]>"
    blob = (r'BLOBFILE\(path = tensor<string, \[\]>\("@model_path/weights/weight.bin"\), '
            r'offset = tensor<uint64, \[\]>\((\d+)\)\)')
    spec = model.Model(specificationVersion=7)
    spec.mlProgram.version = 1
    function = spec.mlProgram.functions["main"]
    function.opset = "CoreML6"
    block = function.block_specializations[function.opset]

    def dimensions(shape):
        return tuple(int(x) for x in shape.split(",") if x.strip())

    def set_type(slot, kind, shape):
        value = slot.tensorType
        value.dataType = kinds[kind]
        value.rank = len(shape)
        for size in shape:
            value.dimensions.add().constant.size = size

    def feature(field, name, shape):
        desc = field.add(name=name)
        desc.type.multiArrayType.dataType = features.ArrayFeatureType.FLOAT16
        desc.type.multiArrayType.shape.extend(shape)

    def attribute(kind, shape, data):
        if match := re.fullmatch(blob, data):
            # Preserve the exact type, offset and bytes of each source tensor.
            value = mil.Value()
            set_type(value.type, kind, shape)
            value.blobFileValue.fileName = "@model_path/weights/weight.bin"
            value.blobFileValue.offset = int(match[1])
            return value
        value = float.fromhex(data) if kind == "fp16" else json.loads(data)
        if kind == "string":
            return create_scalar_value(value)
        array = np.asarray(value, dtype=types[kind]).reshape(shape)
        return create_tensor_value(array) if shape else create_scalar_value(array[()])

    def emit(op, outputs, args, attributes=None):
        index = len(block.operations)
        entry = block.operations.add(type=op)
        entry.attributes["name"].CopyFrom(create_scalar_value(f"op{index}"))
        for key, values in args.items():
            for name in values:
                entry.inputs[key].arguments.add(name=name)
        for key, value in (attributes or {}).items():
            entry.attributes[key].CopyFrom(value)
        for name, (kind, shape) in outputs.items():
            set_type(entry.outputs.add(name=name).type, kind, shape)
        return list(outputs)

    def literal(name, value):
        a = np.asarray(value, dtype=np.bool_ if isinstance(value, bool) else np.int32)
        data = create_tensor_value(a) if a.shape else create_scalar_value(a[()])
        return emit("const", {name: ("bool" if a.dtype == np.bool_ else "int32", a.shape)}, {}, {"val": data})

    input_name, output_name = "melspectrogram_features", "encoder_output_embeds"
    set_type(function.inputs.add(name=input_name).type, "fp16", (1, 128, 1, 3000))
    feature(spec.description.input, input_name, (1, 128, 1, 3000))
    feature(spec.description.output, output_name, (1, 1280, 1, 1500))
    block.outputs.append(output_name)

    # Split only query rows. All 1,500 keys, values and softmax columns
    # participate in every row. Restore row order before the residual path.
    axis = literal("attn_axis", 3)
    interleave = literal("attn_interleave", False)
    width = 256
    sizes = [min(width, 1500 - start) for start in range(0, 1500, width)]
    attention = {}
    layers = 0
    for index, line in enumerate(lines[4:-2]):
        match = re.fullmatch(tensor + r" (\w+) = (\w+)\((.*)\)\[(.+)\];", line.strip())
        if match is None:
            raise ValueError("Unexpected encoder program.")
        kind, dims, name, op, params, meta = match.groups()
        shape = dimensions(dims)
        args = {}
        if params:
            for term in re.split(r", (?=\w+ = )", params):
                key, value = term.split(" = ", 1)
                args[key] = value.strip("()").split(", ")
        if op in ("matmul", "softmax") and shape == (1, 20, 1500, 1500):
            attention[name] = args
            continue
        if op != "matmul":
            attrs = {}
            for term in re.split(r", (?=(?:name|val|indices|lut|mask|nonzero_data|shape) = tensor<)", meta):
                item = re.fullmatch(r"(\w+) = " + tensor + r"\((.*)\)", term)
                if item is None:
                    raise ValueError("Unexpected encoder attribute.")
                if item[1] != "name":
                    attrs[item[1]] = attribute(item[2], dimensions(item[3]), item[4])
            emit(op, {name: (kind, shape)}, args, attrs)
            continue

        softmax = attention.pop(args["y"][0])
        score = attention.pop(softmax["x"][0])
        prefix = f"att{index}_"
        queries = {f"{prefix}q{j}": ("fp16", (1, 20, 64, size)) for j, size in enumerate(sizes)}
        splits = literal(prefix + "sizes", sizes)
        emit("split", queries, {"x": score["x"], "axis": axis, "split_sizes": splits})
        pieces = []
        for j, (query, size) in enumerate(zip(queries, sizes)):
            key = f"{prefix}{j}_"
            scores = ("fp16", (1, 20, size, 1500))
            raw = emit("matmul", {key + "raw": scores}, {**score, "x": [query]})
            weights = emit("softmax", {key + "weights": scores}, {**softmax, "x": raw})
            pieces += emit("matmul", {key + "attended": queries[query]}, {**args, "y": weights})
        emit("concat", {name: (kind, shape)}, {"axis": axis, "interleave": interleave, "values": pieces})
        layers += 1
    if layers != 32 or attention:
        raise ValueError("Unexpected attention layout.")
    return spec


def section(spec, start, stop):
    """Copy the dependency chain between two consecutive residual connections."""
    from coremltools.proto import Model_pb2 as model

    block = spec.mlProgram.functions["main"].block_specializations["CoreML6"]
    incoming = spec.description.input[0].name
    outgoing = spec.description.output[0].name
    wanted = {stop}
    keep = []
    for op in reversed(block.operations):
        if not (wanted - {start}).intersection(value.name for value in op.outputs):
            continue
        keep.append(op)
        wanted.difference_update(value.name for value in op.outputs)
        for values in op.inputs.values():
            wanted.update(arg.name for arg in values.arguments)
    if wanted != {start}:
        raise ValueError("An encoder boundary crossed an unexpected dependency.")

    result = model.Model(specificationVersion=spec.specificationVersion)
    result.mlProgram.version = spec.mlProgram.version
    function = result.mlProgram.functions["main"]
    function.opset = "CoreML6"
    part = function.block_specializations[function.opset]
    # Every intermediate retains the exact [1, 1280, 1, 1500] fp16 residual.
    desc = spec.description.input[0] if start == incoming else spec.description.output[0]
    result.description.input.add().CopyFrom(desc)
    result.description.input[0].name = incoming
    result.description.output.add().CopyFrom(spec.description.output[0])
    if start == incoming:
        source = spec.mlProgram.functions["main"].inputs[0]
    else:
        source = next(val for op in block.operations for val in op.outputs if val.name == start)
    function.inputs.add().CopyFrom(source)
    function.inputs[0].name = incoming
    part.outputs.append(outgoing)
    for original in reversed(keep):
        op = part.operations.add()
        op.CopyFrom(original)
        for params in op.inputs.values():
            for arg in params.arguments:
                if arg.name == start:
                    arg.name = incoming
        for value in op.outputs:
            if value.name == stop:
                value.name = outgoing
    return result


def compile_sections(spec, stage, original):
    import coremltools as ct

    # The decoder can cancel between groups of four encoder layers while
    # preserving every operation and all attention links within each layer.
    bounds = ["melspectrogram_features"]
    bounds += [f"inputs_{1 + 4 * layer}_cast_fp16" for layer in range(4, 32, 4)]
    bounds.append("encoder_output_embeds")
    combined = hashlib.sha256()
    for i, (start, stop) in enumerate(zip(bounds, bounds[1:])):
        name = "AudioEncoder" if i == 0 else f"Section{i}"
        with tempfile.TemporaryDirectory(dir=stage.parent) as scratch:
            temp = Path(scratch)
            (temp / "weights").mkdir()
            # Keep packaging isolated from the installed model directory.
            subprocess.run(["/bin/cp", "-c", original / WEIGHTS, temp / WEIGHTS], check=True)
            package = temp / f"{name}.mlpackage"
            ct.utils.save_spec(section(spec, start, stop), str(package), weights_dir=str(temp / "weights"))
            subprocess.run(["/usr/bin/xcrun", "coremlcompiler", "compile", package, stage],
                           check=True, stdout=subprocess.DEVNULL)
        compiled = stage / f"{name}.mlmodelc"
        verify(compiled, {WEIGHTS: ORIGINAL[WEIGHTS]})
        for filename in ("coremldata.bin", "model.mil", "metadata.json"):
            path = compiled / filename
            if path.is_symlink() or not path.is_file() or path.stat().st_size > 256 * 1024:
                raise ValueError("Bad encoder section.")
            combined.update(hashlib.sha256(path.read_bytes()).digest())
        (compiled / WEIGHTS).unlink()
        (compiled / WEIGHTS).symlink_to(original / WEIGHTS)
    if combined.hexdigest() != GRAPH_DIGEST:
        raise ValueError("The compiler produced an unsupported graph. Nothing was installed.")



def build(output):
    import coremltools as ct

    if ct.__version__ != "9.0":
        raise ValueError("Use coremltools 9.0 in a disposable Python 3.11 environment.")
    original = SOURCE / ENCODER
    verify(original, ORIGINAL)
    if output.exists() or output.is_symlink():
        raise ValueError("Destination exists. The current cache was left in place.")
    output.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if output.parent.is_symlink():
        raise ValueError("Choose a local directory for the cache.")
    with tempfile.TemporaryDirectory(prefix=".building-", dir=output.parent) as scratch:
        temp = Path(scratch).resolve()
        stage = temp / "candidate"
        stage.mkdir(mode=0o700)
        spec = tiled_spec((original / "model.mil").read_text().splitlines())
        compile_sections(spec, stage, original)
        verify(original, ORIGINAL)
        if output.exists() or output.is_symlink():
            raise ValueError("Another run installed a cache. Nothing was replaced.")
        stage.rename(output)
    print("Verified the original and tiled encoder. Wrote only the new cache.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--stage", type=Path, help="Write a comparison folder outside the live store.")
    target.add_argument("--install", action="store_true", help="Create the optional cache for the next warmup.")
    args = parser.parse_args()
    os.umask(0o077)
    output = CACHE
    if args.stage is not None:
        output = args.stage.expanduser().absolute()
        if output.resolve().is_relative_to(BASE.resolve()):
            parser.error("Choose a comparison folder outside the live store.")
    build(output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ImportError, subprocess.CalledProcessError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
