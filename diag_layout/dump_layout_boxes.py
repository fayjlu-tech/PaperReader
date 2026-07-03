#!/usr/bin/env python3
"""
Dump heron layout boxes (pixel space, at a fixed render dpi) to JSON for
consumption by the Swift layer-3 assembly prototype (`diag_assemble/`).

Deliberately emits RAW boxes (no header/footer filtering, no thresholding
beyond the confidence floor) — the Swift side owns the "what to keep, how to
order" recipe, since that recipe is what would actually ship.
"""
import sys, os, glob, subprocess, tempfile, argparse, json

def render_page(pdf_path, page_no, dpi, tmpdir):
    stem = os.path.join(tmpdir, "pg")
    subprocess.run(
        ["pdftoppm", "-png", "-r", str(dpi), "-f", str(page_no), "-l", str(page_no),
         pdf_path, stem],
        check=True, capture_output=True,
    )
    hits = sorted(glob.glob(stem + "*.png"))
    return hits[0] if hits else None

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("corpus")
    ap.add_argument("out_json")
    ap.add_argument("--pages", type=int, default=1)
    ap.add_argument("--conf", type=float, default=0.55)
    ap.add_argument("--dpi", type=int, default=150)
    args = ap.parse_args()

    from huggingface_hub import snapshot_download
    from docling_ibm_models.layoutmodel.layout_predictor import LayoutPredictor
    from PIL import Image

    artifact = snapshot_download(repo_id="ds4sd/docling-layout-heron")
    predictor = LayoutPredictor(artifact, device="cpu", num_threads=4,
                                base_threshold=args.conf)
    print(f"[*] model loaded from {artifact}", file=sys.stderr)

    pdfs = sorted(glob.glob(os.path.join(args.corpus, "*.pdf")))
    result = {}
    with tempfile.TemporaryDirectory() as tmp:
        for pdf in pdfs:
            base = os.path.basename(pdf)
            result[base] = {"dpi": args.dpi, "pages": {}}
            for pg in range(1, args.pages + 1):
                try:
                    png = render_page(pdf, pg, args.dpi, tmp)
                except subprocess.CalledProcessError:
                    continue
                if not png:
                    continue
                img = Image.open(png).convert("RGB")
                preds = list(predictor.predict(img))
                boxes = [
                    {"label": p.get("label", "?"),
                     "conf": round(float(p.get("confidence", 0)), 3),
                     "l": p["l"], "t": p["t"], "r": p["r"], "b": p["b"]}
                    for p in preds
                ]
                result[base]["pages"][str(pg)] = boxes
                print(f"[*] {base[:50]:50s} p{pg} -> {len(boxes)} boxes", file=sys.stderr)

    with open(args.out_json, "w") as f:
        json.dump(result, f, ensure_ascii=False, indent=1)
    print(f"[*] wrote {args.out_json}", file=sys.stderr)

if __name__ == "__main__":
    main()
