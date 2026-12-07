// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// Served from the root of simpane.garume.work. Set PAGES_BASE_PATH (e.g. /simpane) to host it under a path instead.
const base = process.env.PAGES_BASE_PATH || '/';
const repoUrl = 'https://github.com/Garume/simpane';

export default defineConfig({
  site: 'https://simpane.garume.work',
  base,
  integrations: [
    starlight({
      title: 'simpane',
      description: 'Show the iOS Simulator inside Ghostty and use it with your mouse, trackpad and keyboard.',
      logo: { src: './src/assets/logo.svg' },
      favicon: '/logo.svg',
      social: [{ icon: 'github', label: 'GitHub', href: repoUrl }],
      editLink: { baseUrl: `${repoUrl}/edit/main/site/` },
      customCss: [
        '@fontsource/ibm-plex-sans/400.css',
        '@fontsource/ibm-plex-sans/500.css',
        '@fontsource/ibm-plex-sans/600.css',
        '@fontsource/ibm-plex-mono/400.css',
        '@fontsource/ibm-plex-mono/500.css',
        './src/styles/theme.css',
      ],
      components: { ThemeProvider: './src/components/ThemeProvider.astro' },
      sidebar: [
        { label: 'Getting started', items: ['docs', 'docs/installation', 'docs/quick-start'] },
        { label: 'Using simpane', items: ['docs/viewer', 'docs/keyboard', 'docs/recording', 'docs/tools-and-logs', 'docs/android'] },
        { label: 'Reference', items: ['docs/commands', 'docs/how-it-works', 'docs/troubleshooting', 'docs/development'] },
      ],
    }),
  ],
});
