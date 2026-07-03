#!/usr/bin/env python3
"""
Prototype v2: same corpus, but with a PERMISSIVELY-LICENSED layout model.

DocLayout-YOLO (run_layout.py) proved the approach but is AGPL-3.0 — unusable
in a closed-source paid app. This re-runs the identical harness with IBM
Docling's layout model (ds4sd/docling-layout-heron, RT-DETR v2, apache-2.0
weights + MIT code) to confirm detection quality holds when we swap to a model
we can actually ship. Standalone prototype; does NOT touch production code.

Usage:
    run_layout_docling.py <corpus_dir> <out_dir> [--pages N] [--conf C]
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
    ap.add_argument("out")
    ap.add_argument("--pages", type=int, default=1)
    ap.add_argument("--conf", type=float, default=0.3)
    ap.add_argument("--dpi", type=int, default=150)
    args = ap.parse_args()

    from huggingface_hub import snapshot_download
    from docling_ibm_models.layoutmodel.layout_predictor import LayoutPredictor
    from PIL import Image, ImageDraw

    print("[*] downloading docling-layout-heron weights (apache-2.0, cached)...")
    artifact = snapshot_download(repo_id="ds4sd/docling-layout-heron")
    predictor = LayoutPredictor(artifact, device="cpu", num_threads=4,
                                base_threshold=args.conf)
    print(f"[*] model loaded from {artifact}")

    os.makedirs(args.out, exist_ok=True)
    pdfs = sorted(glob.glob(os.path.join(args.corpus, "*.pdf")))
    print(f"[*] {len(pdfs)} PDFs found\n")

    palette = {
        "Title": (220, 30, 30), "Section-header": (200, 30, 120),
        "Text": (30, 120, 220), "List-item": (30, 90, 200),
        "Caption": (30, 160, 60), "Picture": (30, 160, 60),
        "Table": (200, 120, 20), "Formula": (150, 60, 200),
        "Page-header": (130, 130, 130), "Page-footer": (130, 130, 130),
        "Footnote": (130, 130, 130),
    }
    summary = []
    with tempfile.TemporaryDirectory() as tmp:
        for pi, pdf in enumerate(pdfs):
            base = os.path.splitext(os.path.basename(pdf))[0][:60]
            for pg in range(1, args.pages + 1):
                try:
                    png = render_page(pdf, pg, args.dpi, tmp)
                except subprocess.CalledProcessError:
                    png = None
                if not png:
                    continue
                img = Image.open(png).convert("RGB")
                preds = list(predictor.predict(img))
                draw = ImageDraw.Draw(img)
                counts = {}
                for p in preds:
                    label = p.get("label", "?")
                    conf = float(p.get("confidence", 0))
                    l, t, r, b = p["l"], p["t"], p["r"], p["b"]
                    counts[label] = counts.get(label, 0) + 1
                    color = palette.get(label, (0, 0, 0))
                    draw.rectangle([l, t, r, b], outline=color, width=3)
                    draw.text((l + 2, max(0, t - 12)), f"{label} {conf:.2f}", fill=color)
                outname = f"{pi:02d}_{base}_p{pg}.png"
                img.save(os.path.join(args.out, outname))
                summary.append({"pdf": base, "page": pg, "counts": counts,
                                "n": len(preds)})
                cs = ", ".join(f"{k}:{v}" for k, v in sorted(counts.items()))
                print(f"[{pi:02d}] p{pg} {base[:45]:45s} -> {cs or '(none)'}")

    with open(os.path.join(args.out, "summary.json"), "w") as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    print(f"\n[*] annotated PNGs + summary.json written to {args.out}")

if __name__ == "__main__":
    main()
