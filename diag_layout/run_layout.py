#!/usr/bin/env python3
"""
Prototype: document layout analysis on the STEMI-CMR corpus.

Goal (per PaperReader redesign plan): prove that an open-source document
layout model correctly boxes medical-journal pages — the step that the
current geometry-only PDFReflowEngine can only *guess* at. This does NOT
touch production code; it renders pages to PNG, runs DocLayout-YOLO, and
draws labeled region boxes so the result can be eyeballed against the raw PDF.

Usage:
    run_layout.py <corpus_dir> <out_dir> [--pages N] [--conf C]
"""
import sys, os, glob, subprocess, tempfile, argparse, json

def render_page(pdf_path, page_no, dpi, tmpdir):
    """Render one 1-indexed page to PNG via poppler pdftoppm, return path or None."""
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
    ap.add_argument("--pages", type=int, default=1, help="how many leading pages per PDF")
    ap.add_argument("--conf", type=float, default=0.2)
    ap.add_argument("--dpi", type=int, default=150)
    ap.add_argument("--imgsz", type=int, default=1024)
    args = ap.parse_args()

    from huggingface_hub import hf_hub_download
    from doclayout_yolo import YOLOv10
    from PIL import Image, ImageDraw, ImageFont

    print("[*] downloading DocLayout-YOLO weights (cached after first run)...")
    weights = hf_hub_download(
        repo_id="juliozhao/DocLayout-YOLO-DocStructBench",
        filename="doclayout_yolo_docstructbench_imgsz1024.pt",
    )
    model = YOLOv10(weights)
    print(f"[*] model loaded: {weights}")

    os.makedirs(args.out, exist_ok=True)
    pdfs = sorted(glob.glob(os.path.join(args.corpus, "*.pdf")))
    print(f"[*] {len(pdfs)} PDFs found\n")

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
                det = model.predict(png, imgsz=args.imgsz, conf=args.conf,
                                    device="cpu", verbose=False)[0]
                names = det.names
                boxes = det.boxes
                counts = {}
                img = Image.open(png).convert("RGB")
                draw = ImageDraw.Draw(img)
                palette = {
                    "title": (220, 30, 30), "plain text": (30, 120, 220),
                    "figure": (30, 160, 60), "figure_caption": (30, 160, 60),
                    "table": (200, 120, 20), "table_caption": (200, 120, 20),
                    "table_footnote": (200, 120, 20), "isolate_formula": (150, 60, 200),
                    "formula_caption": (150, 60, 200), "abandon": (130, 130, 130),
                }
                items = []
                for b in boxes:
                    cls = names[int(b.cls)]
                    conf = float(b.conf)
                    x1, y1, x2, y2 = [float(v) for v in b.xyxy[0]]
                    counts[cls] = counts.get(cls, 0) + 1
                    items.append((cls, conf, x1, y1, x2, y2))
                    color = palette.get(cls, (0, 0, 0))
                    draw.rectangle([x1, y1, x2, y2], outline=color, width=3)
                    draw.text((x1 + 2, max(0, y1 - 12)), f"{cls} {conf:.2f}", fill=color)
                outname = f"{pi:02d}_{base}_p{pg}.png"
                img.save(os.path.join(args.out, outname))
                summary.append({"pdf": base, "page": pg, "counts": counts,
                                "n": len(items)})
                cs = ", ".join(f"{k}:{v}" for k, v in sorted(counts.items()))
                print(f"[{pi:02d}] p{pg} {base[:45]:45s} -> {cs or '(none)'}")

    with open(os.path.join(args.out, "summary.json"), "w") as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    print(f"\n[*] annotated PNGs + summary.json written to {args.out}")

if __name__ == "__main__":
    main()
