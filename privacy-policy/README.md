# PaperReader Privacy Policy

This repository hosts the privacy policy for PaperReader (爱读文献).

## Publishing to GitHub Pages

This site is automatically published via GitHub Actions when changes are pushed to the `main` branch.

### Manual Deployment

If GitHub Pages is not enabled, follow these steps:

1. Go to your GitHub repository Settings
2. Navigate to **Pages** in the sidebar
3. Under **Source**, select:
   - Branch: `gh-pages` (or create it)
   - Folder: `/ (root)`
4. Click **Save**

### GitHub Actions (Automatic Deployment)

The workflow in `.github/workflows/deploy.yml` automatically deploys changes to GitHub Pages whenever you push to `main`.

## Files

- `index.html` - Chinese version (default)
- `en.html` - English version

## Preview Locally

Simply open `index.html` in your browser, or use a local server:

```bash
cd privacy-policy
python -m http.server 8000
# Then open http://localhost:8000
```

## Custom Domain

If using a custom domain (e.g., `paperreader.app`):

1. Add your domain in GitHub Pages settings
2. Create a `CNAME` file with your domain
3. Configure DNS records at your domain registrar

## License

Copyright © 2026 PaperReader. All rights reserved.
