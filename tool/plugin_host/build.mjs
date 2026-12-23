// Bundles src/host.js into assets/js/plugin_host.js.
import { build } from 'esbuild';

await build({
  entryPoints: ['src/host.js'],
  outfile: '../../assets/js/plugin_host.js',
  bundle: true,
  minify: true,
  format: 'iife',
  target: 'es2020',
  platform: 'browser',
  charset: 'utf8',
  legalComments: 'eof',
  define: { 'process.env.NODE_ENV': '"production"' },
});
