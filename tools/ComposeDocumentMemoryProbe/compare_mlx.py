"""Two fixed synthetic requests. Use existing local weights, never a model ID."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")


def main():
    probe, directory, *options = sys.argv[1:]
    if options not in ([], ["--compact-writing"]):
        raise SystemExit("Expected only an optional --compact-writing flag.")
    model_path = Path(directory).resolve(strict=True)
    config = json.loads((model_path / "config.json").read_text())
    if (config.get("model_type"), config.get("num_hidden_layers"),
            config.get("hidden_size"), config.get("quantization", {}).get("bits")) != ("llama", 28, 3072, 4):
        raise SystemExit("Expected a local Llama 3.2 3B 4-bit MLX conversion.")
    if not (model_path / "model.safetensors").is_file():
        raise SystemExit("Missing local weights.")

    from mlx_lm import load, stream_generate
    from mlx_lm.sample_utils import make_sampler

    start = time.monotonic()
    model, tokenizer = load(str(model_path), tokenizer_config={"trust_remote_code": False},
                            trust_remote_code=False)
    print(f"MLX load_ms={round(1000 * (time.monotonic() - start))}", flush=True)
    seen = []
    with subprocess.Popen([probe, "--correction-pairs", "--mlx-stdio", "--show-synthetic", *options],
                          text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        try:
            for line in child.stdout:
                if not line.startswith("SYNTHETIC "):
                    print(line, end="", flush=True)
                    continue
                item = json.loads(line.removeprefix("SYNTHETIC "))
                if item["id"] not in ("pilot", "twoDates") or item["id"] in seen:
                    raise SystemExit("Unexpected synthetic request.")
                seen.append(item["id"])
                messages = [{"role": role, "content": item[role]} for role in ("system", "user")]
                tokens = tokenizer.apply_chat_template(messages, tokenize=True, add_generation_prompt=True)
                chunks = []
                reason = None
                for part in stream_generate(model, tokenizer, prompt=tokens, max_tokens=256,
                                            sampler=make_sampler(temp=0.0)):
                    chunks.append(part.text)
                    reason = part.finish_reason
                if reason != "stop":
                    raise SystemExit("Incomplete local generation.")
                child.stdin.write(json.dumps({"id": item["id"], "draft": "".join(chunks)}) + "\n")
                child.stdin.flush()
        finally:
            child.stdin.close()
        if child.wait(timeout=10) or seen != ["pilot", "twoDates"]:
            raise SystemExit("Incomplete or rejected MLX comparison.")


if __name__ == "__main__":
    main()
