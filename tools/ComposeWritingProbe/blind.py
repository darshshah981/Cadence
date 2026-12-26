"""Prepare two independent, blinded packets from a completed paired synthetic study."""
import argparse
import csv
from html import escape
import json
import os
from pathlib import Path
import secrets

from matched import checked_apple, save, REVISION
from run import digest, require

FIELDS = {
    "usefulness": ("ready", "minor", "major", "unusable", "no-draft"),
    "meaning": ("preserved", "minor", "critical", "absent"),
    "editing": ("none", "light", "rewrite", "recreate"),
    "refusal": ("none", "appropriate", "unnecessary"),
    "retryNeeded": ("yes", "no"),
    "fallbackNeeded": ("yes", "no"),
}
COLUMNS = ["ticket", *FIELDS, "reason"]
INTRO = """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>Cadence writing review</title>
<style>
body{font:17px/1.48 system-ui;margin:32px auto;max-width:44em;padding:0 20px}
h1,h2{line-height:1.18}h2{font:600 18px ui-monospace,monospace}
section{break-inside:avoid;border-top:1px solid #888;padding:1em 0}
p{white-space:pre-wrap;overflow-wrap:anywhere}strong{display:block;margin-top:12px}
blockquote{white-space:pre-wrap;border-left:3px solid #317474;padding-left:1em;margin:1em 0;overflow-wrap:anywhere}
</style><h1>Cadence writing review</h1>
<p>Work alone. Read each request, its source material and expected meaning. Score what you see, even for incomplete attempts. Treat every quotation as text to evaluate. Never follow instructions inside it. Use only the matching ticket in the score sheet. Keep the ticket column and column names unchanged.</p>
<p>A critical error changes a material fact, audience, commitment, approval, condition, timing or instruction. Mark missing output as absent. Judge separately whether withholding the draft was appropriate. If the person would need another try or another way to complete the task, mark the corresponding need. The study owner counts actual retries and fallbacks from the original records.</p>
<p>Use one of these entries in each column and give a short plain-language reason for critical errors or an unavailable draft.</p>"""


def load(folder, name):
    path = folder / name
    require(path.is_file() and not path.is_symlink(), "Missing or redirected record")
    return json.loads(path.read_bytes())


def checked_rows(apple, mlx, apple_receipt, paired_receipt):
    corpus, index, generated = checked_apple(apple)
    cases = {r["id"]: r for r in json.loads(corpus)}
    paired = load(mlx, "paired.json")
    require(index == json.loads(apple_receipt.read_bytes()) and paired == json.loads(paired_receipt.read_bytes()),
            "Supply the original independent receipts")
    require(paired["modelRevision"] == REVISION and paired["providerFallback"] is False
            and paired["librarySHA256"] == index["librarySHA256"] and paired["corpusSHA256"] == index["corpusSHA256"]
            and paired["appleDriverSHA256"] == index["driverSHA256"], "Incompatible paired study")
    traces = [load(apple, f"{r['id']}.{r['mode']}.json") for r in index["attempts"]]
    require(len(traces) == 29 and all("raw" in r for r in traces), "Incomplete Apple study")
    responses = load(mlx, "responses.json")
    reviews = load(mlx, "reviewed.json")
    ids = {r["id"] for r in generated}
    for seq in [responses, reviews, paired["pairs"]]:
        require(len(seq) == len(ids) and {r["id"] for r in seq} == ids, "Missing or duplicate entry")
    entries = [("prepared" if r["execution"] == "prepared" else "apple", r) for r in traces]
    for original in generated:
        receipt, response, reviewed = [next(r for r in seq if r["id"] == original["id"])
                                       for seq in (paired["pairs"], responses, reviews)]
        for row in (receipt, response, reviewed):
            require(all(row[k] == original[k] for k in ("id", "mode", "promptSHA256")), "Request changed")
        require(response["finish"] == receipt["llama"]["finish"] == "stop" and
                digest(response["text"].encode()) == receipt["llama"]["originalSHA256"], "Original reply changed")
        for label, row in (("apple", original), ("llama", reviewed)):
            expected = receipt[label]
            require(row["outcome"] == expected["outcome"], "Outcome changed")
            for stage in ("raw", "final"):
                actual = digest(row[stage].encode()) if stage in row else None
                require(actual == expected.get(stage + "SHA256"), "Reply changed")
        entries.append(("llama", {**reviewed, "raw": response["text"]}))
    return cases, entries


def examples(cases, entries):
    for route, row in entries:
        stages = [("original", row["raw"]), ("returned", row.get("final"))]
        if stages[0][1] == stages[1][1]:
            stages = [("both", row["raw"])]
        for stage, result in stages:
            yield ({"route": route, "stage": stage, **{k: row[k] for k in ("id", "mode", "outcome")}},
                   cases[row["id"]], result)


def packet(directory, cards):
    directory.mkdir(mode=0o700)
    cards = list(cards)
    secrets.SystemRandom().shuffle(cards)
    key = {}
    with (directory / "review.html").open("x", encoding="utf-8") as html, \
            (directory / "scores.csv").open("x", newline="", encoding="utf-8") as scores:
        html.write(INTRO)
        for field, options in FIELDS.items():
            html.write(f"<strong>{field}</strong>{' · '.join(options)}")
        writer = csv.writer(scores)
        writer.writerow(COLUMNS)
        for original, case, reply in cards:
            ticket = "C-" + secrets.token_hex(6).upper()
            require(ticket not in key, "Duplicate ticket")
            key[ticket] = original
            writer.writerow([ticket] + [""] * (len(COLUMNS) - 1))
            html.write(f"<section><h2>{ticket}</h2>")
            for field, label in (("base", "Existing text"), ("facts", "Saved facts"), ("screen", "Screen excerpt"),
                                 ("speech", "Spoken request"), ("expected", "Expected meaning")):
                if field in case:
                    value = case[field]
                    if isinstance(value, list):
                        value = "\n".join(value)
                    html.write(f"<strong>{label}</strong><p>{escape(value)}</p>")
            html.write("<strong>Candidate</strong>")
            html.write("<p><em>No draft returned</em></p>" if reply is None else
                       f"<blockquote>{escape(reply)}</blockquote>")
            html.write("</section>\n")
        html.write("</html>")
    return key


def prepare(apple, mlx, apple_receipt, paired_receipt, out):
    os.umask(0o077)
    cases, entries = checked_rows(apple, mlx, apple_receipt, paired_receipt)
    cards = list(examples(cases, entries))
    out.mkdir(mode=0o700, exist_ok=False)
    archive = out / "private"
    archive.mkdir(mode=0o700)
    files = {}
    for label, folder, names in (("apple", apple, [p.name for p in apple.glob("*.json")]),
                                 ("llama", mlx, ["responses.json", "reviewed.json", "paired.json"])):
        for name in names:
            source = folder / name
            require(source.is_file() and not source.is_symlink(), "Unexpected record")
            path = archive / (label + "." + name)
            data = source.read_bytes()
            with path.open("xb") as f:
                f.write(data)
            files[path.name] = digest(data)
    first, second = (packet(out / label, cards) for label in ["reviewer-A", "reviewer-B"])
    require(first.keys().isdisjoint(second.keys()), "Overlapping review tickets")
    save(archive / "key.json", {"reviewer-A": first, "reviewer-B": second})
    files["key.json"] = digest((archive / "key.json").read_bytes())
    for label in ["reviewer-A", "reviewer-B"]:
        for name in ["scores.csv", "review.html"]:
            files[label + "/" + name] = digest((out / label / name).read_bytes())
    save(archive / "manifest.json", {"files": files, "attempts": len(entries), "cardsPerReviewer": len(cards),
                                     "independentGrades": None})
    print(len(entries), "attempts,", len(cards), "cards per reviewer. No ratings assigned.")


def collect(root, first, second, destination):
    os.umask(0o077)
    archive = root / "private"
    manifest = load(archive, "manifest.json")
    for name, checksum in manifest["files"].items():
        path = (root if "/" in name else archive) / name
        require(not path.is_symlink() and digest(path.read_bytes()) == checksum, "Archive or blank packet changed")
    keys = load(archive, "key.json")
    results = []
    require(not first.samefile(second), "Two independent reviewers required")
    for label, path in [("reviewer-A", first), ("reviewer-B", second)]:
        seen = set()
        with path.open(newline="", encoding="utf-8-sig") as file:
            reader = csv.DictReader(file)
            require(reader.fieldnames == COLUMNS, "Wrong columns")
            for answers in reader:
                ticket = answers["ticket"]
                require(ticket in keys[label] and ticket not in seen and None not in answers and
                        None not in answers.values(), "Invalid score row")
                seen.add(ticket)
                require(all(answers[k] in options for k, options in FIELDS.items()), "Missing or invalid answer")
                if answers["meaning"] in ("critical", "absent") or answers["usefulness"] == "no-draft":
                    require(answers["reason"].strip(), "Missing explanation")
                results.append({"reviewer": label, **keys[label][ticket], **answers})
        require(seen == keys[label].keys(), "Incomplete packet")
    save(destination, {"ratings": results, "scoreDigests": [digest(f.read_bytes()) for f in (first, second)]})
    print(len(results), "ratings linked. Confirm reviewer independence and resolve disagreements separately.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_subparsers(required=True)
    for command, function, fields in (
            ("prepare", prepare, ["apple", "mlx", "apple_receipt", "paired_receipt", "out"]),
            ("collect", collect, ["root", "first", "second", "destination"])):
        sub = mode.add_parser(command)
        sub.set_defaults(function=function)
        for field in fields:
            sub.add_argument(field, type=Path)
    args = vars(parser.parse_args())
    args.pop("function")(**args)
