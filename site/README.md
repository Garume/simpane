# simpane docs

The documentation site, built with [Astro](https://astro.build) and [Starlight](https://starlight.astro.build) as static files.
Pages are in `src/content/docs/docs`; the landing page is `src/pages/index.astro`.

```sh
npm install
npm run dev      # http://localhost:4321
npm run build    # static files in dist/
```

`.github/workflows/docs.yml` builds it with `PAGES_BASE_PATH=/simpane` and publishes it to GitHub Pages.
Links between doc pages are relative (`../keyboard/`) so that they work under that base path.
The screenshots in `public/screenshots` are taken from simpane itself with `FakeTerminal.screenshot()`
(`tools/fake_terminal.py`).
