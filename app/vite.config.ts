import { fileURLToPath, URL } from 'node:url';
import { defineConfig, loadEnv } from 'vite';
import vue from '@vitejs/plugin-vue';
import { VitePWA } from 'vite-plugin-pwa';
import { visualizer } from 'rollup-plugin-visualizer';
import type { PluginOption } from 'vite';
import type { UserConfig } from 'vite';
import { visualizationChunkForModule } from './build/heavy-visualization-packages.mjs';
import { signedInViewChunks } from './build/signed-in-view-chunks';
import { routeBundleModulesPlugin } from './build/route-bundle-modules-plugin';
import { NAVIGATION_DENYLIST } from './src/pwa/navigation';

function manualChunkForModule(id: string): string | undefined {
  // Rollup otherwise places CommonJS interop helpers in the first manual chunk
  // that needs them. Keeping them separate prevents a Cytoscape route chunk
  // from importing NGL only for that tiny helper.
  if (id.includes('commonjsHelpers')) return 'commonjs';
  const visualizationChunk = visualizationChunkForModule(id);
  if (visualizationChunk) return visualizationChunk;
  if (/[/\\]node_modules[/\\](?:vue|vue-router|pinia|@vue)[/\\]/.test(id)) return 'vendor';
  if (/[/\\]node_modules[/\\](?:bootstrap|bootstrap-vue-next|@popperjs)[/\\]/.test(id)) {
    return 'bootstrap';
  }

  return undefined;
}

function sanitizeVendorTransitionsPlugin(): PluginOption {
  return {
    name: 'sanitize-vendor-transitions',
    enforce: 'pre',
    transform(code: string, id: string) {
      if (id.includes('bootstrap') && id.includes('.css')) {
        return {
          code: code
            .replace(/transition:\s*height\s*0\.35s\s*ease;/g, 'transition: opacity 0.35s ease;')
            .replace(/transition:\s*width\s*0\.35s\s*ease;/g, 'transition: opacity 0.35s ease;')
            .replace(
              /--bs-progress-bar-transition:\s*width\s*0\.6s\s*ease;/g,
              '--bs-progress-bar-transition: none;'
            ),
          map: null,
        };
      }
    },
  };
}

export function createViteConfig(mode: string): UserConfig {
  const env = loadEnv(mode, process.cwd(), '');
  const configuredApiUrl = process.env.VITE_API_URL || env.VITE_API_URL;
  const apiProxyTarget = configuredApiUrl?.trim() || 'http://traefik:80';
  const configuredMcpUrl = process.env.VITE_MCP_PROXY_TARGET || env.VITE_MCP_PROXY_TARGET;
  const mcpProxyTarget = configuredMcpUrl?.trim() || 'http://127.0.0.1:8787';
  const isBundleBudgetBuild = process.env.BUNDLE_BUDGET === 'true';
  const isBrowserMcpInfoRequest = (req: { method?: string; headers: { accept?: string } }) => {
    const accept = req.headers.accept ?? '';
    return (
      req.method === 'GET' && accept.includes('text/html') && !accept.includes('text/event-stream')
    );
  };
  const stripMcpPrefix = (path: string) => {
    const stripped = path.replace(/^\/mcp(?=\/|$)/, '');
    return stripped || '/';
  };

  return {
    plugins: [
      sanitizeVendorTransitionsPlugin(),
      vue(),
      ...(isBundleBudgetBuild ? [routeBundleModulesPlugin()] : []),
      VitePWA({
        registerType: 'prompt',
        workbox: {
          // The build emits ~250 content-hashed chunks. The Workbox default
          // precaches every one of them, so on a first visit the service worker
          // downloads several MB in the background — competing with the landing
          // page's critical render path (this was pulling the 1.3 MB 3D viewer
          // and 0.7 MB markdown renderer onto the home page network window).
          // Instead, exclude the largest route-only chunks from precache and
          // cache them at runtime on first use, so first paint is never slowed
          // by code the home page does not execute.
          globPatterns: ['**/*.{js,css,html,ico,png,svg,woff2,webmanifest}'],
          globIgnores: [
            '**/stats.html', // #535: analyzer report is never precached (and is stripped/404'd in prod)
            '**/ngl-*.js', // ~1.3 MB — 3D structure viewer (gene detail only)
            '**/exceljs*.js', // ~0.9 MB — spreadsheet export (downloads only)
            '**/ApiView-*.{js,css}', // ~1.5 MB — Swagger UI (API docs page only)
            '**/useMarkdownRenderer-*.js', // ~0.7 MB — markdown (CMS/admin only)
            '**/cytoscape-*.js', // graph layout/rendering (analysis detail only)
            '**/geneNetworkLayout.worker-*.js', // ~0.6 MB — gene-network layout worker (gene networks only)
            '**/viz-*.js', // d3 + UpSet.js visualizations (analysis detail only)
            '**/FileSaver*.js', // export download helper (not needed until export)
            ...signedInViewChunks(), // admin, curation and review pages (signed-in users only)
          ],
          navigateFallbackDenylist: NAVIGATION_DENYLIST,
          cleanupOutdatedCaches: true,
          runtimeCaching: [
            {
              // Content-hashed build assets are immutable, so CacheFirst is safe
              // and makes the excluded chunks offline-capable after first use.
              urlPattern: /\/assets\/.*\.(?:js|css|woff2?)$/,
              handler: 'CacheFirst',
              options: {
                cacheName: 'sysndd-runtime-assets',
                expiration: { maxEntries: 300, maxAgeSeconds: 60 * 60 * 24 * 30 },
                cacheableResponse: { statuses: [0, 200] },
              },
            },
          ],
        },
        manifest: {
          name: 'SysNDD',
          short_name: 'SysNDD',
          start_url: './',
          theme_color: '#EAADBA',
          icons: [
            {
              src: './img/icons/android-chrome-192x192.png',
              sizes: '192x192',
              type: 'image/png',
            },
            {
              src: './img/icons/android-chrome-512x512.png',
              sizes: '512x512',
              type: 'image/png',
            },
            {
              src: './img/icons/android-chrome-maskable-192x192.png',
              sizes: '192x192',
              type: 'image/png',
              purpose: 'maskable',
            },
            {
              src: './img/icons/android-chrome-maskable-512x512.png',
              sizes: '512x512',
              type: 'image/png',
              purpose: 'maskable',
            },
            {
              src: './img/icons/apple-touch-icon-60x60.png',
              sizes: '60x60',
              type: 'image/png',
            },
            {
              src: './img/icons/apple-touch-icon-76x76.png',
              sizes: '76x76',
              type: 'image/png',
            },
            {
              src: './img/icons/apple-touch-icon-120x120.png',
              sizes: '120x120',
              type: 'image/png',
            },
            {
              src: './img/icons/apple-touch-icon-152x152.png',
              sizes: '152x152',
              type: 'image/png',
            },
            {
              src: './img/icons/apple-touch-icon-180x180.png',
              sizes: '180x180',
              type: 'image/png',
            },
            {
              src: './img/icons/apple-touch-icon.png',
              sizes: '180x180',
              type: 'image/png',
            },
            {
              src: './img/icons/favicon-16x16.png',
              sizes: '16x16',
              type: 'image/png',
            },
            {
              src: './img/icons/favicon-32x32.png',
              sizes: '32x32',
              type: 'image/png',
            },
            {
              src: './img/icons/msapplication-icon-144x144.png',
              sizes: '144x144',
              type: 'image/png',
            },
            {
              src: './img/icons/mstile-150x150.png',
              sizes: '150x150',
              type: 'image/png',
            },
          ],
        },
      }),
      // #535: only emit the bundle-analyzer report when explicitly analyzing,
      // so normal/production builds never write a public dist/stats.html.
      ...(process.env.ANALYZE === 'true'
        ? [
            visualizer({
              filename: './dist/stats.html',
              open: true,
              gzipSize: true,
              brotliSize: true,
              template: 'treemap',
            }) as unknown as PluginOption,
          ]
        : []),
    ],

    resolve: {
      alias: {
        '@': fileURLToPath(new URL('./src', import.meta.url)),
      },
    },

    // Vue 3 feature flags (replaces webpack.DefinePlugin)
    define: {
      __VUE_OPTIONS_API__: true,
      __VUE_PROD_DEVTOOLS__: false,
      __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: false,
    },

    server: {
      host: '0.0.0.0', // Docker requirement
      port: 5173, // Vite default, avoids conflict with Vue CLI 8080
      strictPort: true, // Fail if port unavailable
      allowedHosts: true, // Allow Docker/Traefik proxy hosts
      watch: {
        usePolling: true, // CRITICAL for Docker HMR
        interval: 100,
      },
      hmr: {
        clientPort: 5173,
      },
      // API Proxy - routes /api requests to the backend via Traefik
      // In Docker: uses Traefik for load balancing with sticky sessions
      // On host: set VITE_API_URL=http://localhost (through Traefik)
      proxy: {
        '/api': {
          target: apiProxyTarget,
          changeOrigin: true,
          // Inside Docker the proxy target is 'traefik' but Traefik routes by Host
          // header expecting 'localhost'. Only override when using the default target;
          // when VITE_API_URL is set the caller controls the target host directly.
          ...(configuredApiUrl?.trim() ? {} : { headers: { Host: 'localhost' } }),
        },
        '/mcp': {
          target: mcpProxyTarget,
          changeOrigin: true,
          rewrite: stripMcpPrefix,
          bypass: (req) => (isBrowserMcpInfoRequest(req) ? req.url : undefined),
        },
      },
    },

    css: {
      preprocessorOptions: {
        scss: {
          api: 'modern-compiler' as const, // For @use support
          // Note: additionalData removed - was causing circular import in custom.scss
          // SCSS variables are imported explicitly where needed
        } as any, // Temporary: Vite types don't include 'api' option yet
      },
    },

    // Optimization for dependencies that need pre-bundling
    optimizeDeps: {
      include: [
        'exceljs',
        'ngl',
        'cytoscape',
        'cytoscape-fcose',
        'cytoscape-svg',
        'd3',
        'chart.js',
      ],
    },

    build: {
      outDir: 'dist',
      manifest: isBundleBudgetBuild,
      sourcemap: false, // #535: no production source maps emitted (no upload step consumes them)
      chunkSizeWarningLimit: 500, // Warn on chunks > 500KB (bootstrap is close at 300KB raw)
      rollupOptions: {
        output: {
          manualChunks: manualChunkForModule,
        },
      },
    },
  };
}

// https://vite.dev/config/
export default defineConfig(({ mode }) => createViteConfig(mode));
