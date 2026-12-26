import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const read = (name: string) =>
  readFileSync(resolve(process.cwd(), 'docker/nginx', name), 'utf8').replace(/^\s*#.*$/gm, '');

const csp = /add_header Content-Security-Policy "([^"]+)"/.exec(read('security-headers.conf'))![1];
const directive = (name: string) =>
  csp
    .split(';')
    .map((part) => part.trim().split(/\s+/))
    .find(([key]) => key === name)
    ?.slice(1);

describe('Content-Security-Policy', () => {
  it('lets the structure viewer load AlphaFold files and start its worker', () => {
    expect(directive('connect-src')).toEqual(["'self'", 'https://alphafold.ebi.ac.uk']);
    expect(directive('worker-src')).toEqual(["'self'", 'blob:']);
  });

  it('keeps generated blobs and inline code out of script-src and img-src', () => {
    expect(directive('default-src')).toEqual(["'none'"]);
    expect(directive('script-src')).not.toContain('blob:');
    expect(directive('script-src')).not.toContain("'unsafe-inline'");
    expect(directive('img-src')).toEqual(["'self'", 'data:']);
  });
});

describe('nginx locations', () => {
  const locations = read('local.conf')
    .split(/^\s*location /m)
    .slice(1);

  it('sends the security headers from every location', () => {
    for (const block of locations) {
      expect(block).toContain('include /etc/nginx/security-headers.conf;');
    }
  });

  it('sends at most one Cache-Control header per response', () => {
    for (const block of locations) {
      const headers = block.match(/add_header Cache-Control|^\s*expires /gm) ?? [];
      expect(headers.length, block.split('\n')[0]).toBeLessThanOrEqual(1);
    }
  });

  it('accepts request lines as long as a filtered table link', () => {
    expect(read('nginx.conf')).toMatch(/large_client_header_buffers 4 8k;/);
  });
});
