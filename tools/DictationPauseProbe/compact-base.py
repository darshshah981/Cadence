#!/usr/bin/env python3
"""Build a local, optional Base English decoder cache. No network or audio access."""

import argparse
import hashlib
import os
from pathlib import Path
import sys
import tempfile

BASE = Path.home() / "Library/Application Support/Cadence/WhisperKit"
SOURCE = Path("models/argmaxinc/whisperkit-coreml/openai_whisper-base.en")
CACHE = Path("Optimizations/base.en-int8-v1")
ORIGINAL = {
    "model.mlmodel": "72f1214f7c8b26e467dd8233572eaa5cbe200f30a36b918d4c289f9fc8c4f401",
    "weights/weight.bin": "4649599bd2d97f87ffc716e6da2f61a06c06ac5a9424dd23edc3d4bf66fb6221",
}
COMPACT = {
    "model.mil": "de0dbc0b3a930812ddbcdb714ff955dac329cb91037355f89a9e831211b40022",
    "weights/weight.bin": "95082c5e7f49c8dcee48431ab44033bc77e04c22207a84fb09f37ef0c02e96c1",
}


def verify(folder, expected):
    for name, digest in expected.items():
        path = folder / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Missing or linked {name}")
        with path.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                raise ValueError(f"Unrecognized {name}. No cache was installed.")


def build(base, output):
    import coremltools as ct

    if ct.__version__ != "9.0":
        raise ValueError("Use coremltools 9.0 in a disposable Python 3.11 environment.")
    source = base / SOURCE
    decoder = source / "TextDecoder.mlmodelc"
    verify(decoder, ORIGINAL)
    if output.exists() or output.is_symlink():
        raise ValueError("Destination already exists. The current cache was left in place.")
    output.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if output.parent.is_symlink():
        raise ValueError("The cache parent must be a local directory.")
    with tempfile.TemporaryDirectory(prefix=".building-", dir=output.parent) as scratch:
        stage = Path(scratch) / "candidate"
        stage.mkdir(mode=0o700)
        # Keep the original encoder and audio transform. Do not duplicate the
        # model folder, tokenizer or the user's downloaded weights.
        for name in ("AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "config.json", "generation_config.json"):
            original = source / name
            if not original.exists() or original.is_symlink():
                raise ValueError(f"Missing or linked {name}")
            (stage / name).symlink_to(original.resolve())
        spec = ct.utils.load_spec(str(decoder / "model.mlmodel"))
        model = ct.models.MLModel(spec, weights_dir=str(decoder / "weights"), skip_model_load=True)
        opt = ct.optimize.coreml
        policy = opt.OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=16384
        )
        compact = opt.linear_quantize_weights(model, config=opt.OptimizationConfig(global_config=policy))
        package = str(Path(scratch) / "TextDecoder.mlpackage")
        compact.save(package)
        result = stage / "TextDecoder.mlmodelc"
        ct.models.utils.compile_model(package, destination_path=str(result))
        verify(result, COMPACT)
        verify(decoder, ORIGINAL)
        if output.exists() or output.is_symlink():
            raise ValueError("Another run installed a cache. Nothing was replaced.")
        stage.rename(output)
    print("Verified the original and compact decoder. Wrote only the new cache.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--stage", type=Path, help="Write an isolated comparison folder outside the live model store.")
    target.add_argument("--install", action="store_true", help="Create the optional cache for the next model warmup.")
    args = parser.parse_args()
    os.umask(0o077)
    if args.stage is not None:
        output = args.stage.expanduser().absolute()
        if output.resolve().is_relative_to(BASE.resolve()):
            parser.error("Choose a comparison folder outside the live store.")
    else:
        output = BASE / CACHE
    build(BASE, output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ImportError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
