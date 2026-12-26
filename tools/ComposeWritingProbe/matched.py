"""Compare a completed Apple study to the pinned offline MLX experiment."""
import argparse
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

from run import HERE, CORPUS, build_probe, digest, require, summarize

REVISION = "7f0dc925e0d0afb0322d96f9255cfddf2ba5636e"
FILES = {
    "config.json": "c546925585e48f43890d9dc5150df4fec73dd3780d92961c5ace451934cc4cd6",
    "model.safetensors": "d75e1ee0ea653cc5b76191ec934c7c0d568e94d4e47846619f1f4bc715b7b265",
    "model.safetensors.index.json": "2ef31fa0b9dcda01f87835851d5e1d5a39ab6258ae618af6ea864c3747e556e4",
    "special_tokens_map.json": "6f38c73729248f6c127296386e3cdde96e254636cc58b4169d3fd32328d9a8ec",
    "tokenizer.json": "6b9e4e7fb171f92fd137b777cc2714bf87d11576700a1dcd7a399e7bbe39537b",
    "tokenizer_config.json": "022d5ae3df4737998ab97d8f31ac2bcb4c06dd8ebe5a8aba2b4aceef1e5ea7d3"
}


def save(path, data):
    with path.open("x") as handle:
        json.dump(data, handle, indent=2, ensure_ascii=False, sort_keys=True)
        handle.write("\n")


def checked_apple(folder):
    require(folder.parent != Path("/private/tmp") and Path("/private/tmp") in folder.parents and
            folder.name.startswith("compose-study."), "Expected private Compose study directory")
    corpus = (HERE / "cases.json").read_bytes()
    index = json.loads((folder / "index.json").read_bytes())
    require(digest(corpus) == index["corpusSHA256"] == CORPUS, "Unknown corpus")
    require(summarize(folder, json.loads(corpus)) == index["attempts"], "Apple traces changed")
    rows = [r for r in index["attempts"] if r["execution"] == "generation"]
    require(len(rows) == len({r["id"] for r in rows}) == 17, "Need one genuine model call per example")
    return corpus, index, [json.loads((folder / f"{r['id']}.{r['mode']}.json").read_bytes()) for r in rows]


def generate(inputs, weights):
    require(weights.name == REVISION and {p.name for p in weights.iterdir()} == set(FILES),
            "Expected only the pinned Llama 3.2 3B Instruct conversion")
    for name, expected in FILES.items():
        path = weights / name
        require(not path.is_symlink() and path.is_file(), "Unexpected model layout")
        with path.open("rb") as file:
            require(hashlib.file_digest(file, "sha256").hexdigest() == expected, "Model file changed")
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
    from mlx_lm import load, stream_generate
    from mlx_lm.sample_utils import make_sampler

    started = time.monotonic()
    model, tokenizer = load(str(weights), tokenizer_config={"trust_remote_code": False}, trust_remote_code=False)
    load_ms = round((time.monotonic() - started) * 1000)
    responses = []
    for item in inputs:
        request = [{"role": key, "content": item[key]} for key in ("system", "user")]
        started = time.monotonic()
        prompt = tokenizer.apply_chat_template(request, tokenize=True, add_generation_prompt=True)
        pieces, finish = [], "empty"
        for part in stream_generate(model, tokenizer, prompt=prompt, max_tokens=512,
                                    sampler=make_sampler(temp=0.0)):
            pieces.append(part.text)
            finish = part.finish_reason or "incomplete"
        responses.append({key: item[key] for key in ("id", "mode", "promptSHA256")} |
                         {"text": "".join(pieces), "finish": finish,
                          "elapsedMs": round((time.monotonic() - started) * 1000)})
        print("Generated", len(responses), "of", len(inputs), "finish", finish, flush=True)
    return load_ms, responses


def compare(derived, apple, weights):
    os.umask(0o077)
    corpus, index, rows = checked_apple(apple)
    out = Path(tempfile.mkdtemp(prefix="compose-study.mlx-", dir=apple.parent))
    print("Private run", out.name, flush=True)
    tool, library, env = build_probe(derived, out)
    require(digest(library.read_bytes()) == index["librarySHA256"], "Use the original app binary")
    load_ms, responses = generate(rows, weights)
    save(out / "responses.json", responses)
    subprocess.run([tool, library, "--review-offline"], input=corpus, cwd=out, env=env,
                   timeout=120, check=True)
    require(digest(library.read_bytes()) == index["librarySHA256"], "Application changed")
    reviewed = json.loads((out / "reviewed.json").read_bytes())
    require(len(reviewed) == 17, "Missing reviews")
    measurements = []
    for original, response in zip(rows, responses, strict=True):
        review = next(r for r in reviewed if r["id"] == original["id"])
        for k in ("id", "mode", "promptSHA256"):
            require(original[k] == review[k] == response[k], "Unmatched prompt")
        record = {k: original[k] for k in ("id", "mode", "promptSHA256", "route")}
        for engine, row in (("apple", original), ("llama", review)):
            record[engine] = {"outcome": row["outcome"],
                              "elapsedMs": (original if engine == "apple" else response)["elapsedMs"],
                              **{key + "SHA256": digest(row[key].encode()) for key in ("raw", "final") if key in row}}
        record["llama"]["finish"] = response["finish"]
        record["llama"]["originalSHA256"] = digest(response["text"].encode())
        measurements.append(record)
    summary = {"schema": 1, "corpusSHA256": CORPUS, "librarySHA256": index["librarySHA256"],
               "appleDriverSHA256": index["driverSHA256"], "reviewDriverSHA256": digest((HERE / "Probe.swift").read_bytes()),
               "offlineDriverSHA256": digest(Path(__file__).read_bytes()), "os": index["os"],
               "apple": "SystemLanguageModel.default", "llama": "mlx-community/Llama-3.2-3B-Instruct-4bit",
               "modelRevision": REVISION, "loadMs": load_ms,
               "versions": {p: importlib.metadata.version(p) for p in ["mlx", "mlx-lm"]},
               "providerFallback": False, "humanRatings": None, "pairs": measurements}
    save(out / "paired.json", summary)
    print("Matched and reviewed", len(measurements), "model calls per route. Prepared drafts excluded.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ["derived", "apple", "weights"]:
        parser.add_argument(key, type=lambda x: Path(x).resolve(strict=True))
    args = parser.parse_args()
    compare(args.derived, args.apple, args.weights)
