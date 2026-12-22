import { describe, expect, it } from 'vitest';
import { NAVIGATION_DENYLIST, withServerShell, withoutServerShell } from './navigation';

const answeredByServer = (url: string) => NAVIGATION_DENYLIST.some((pattern) => pattern.test(url));

describe('NAVIGATION_DENYLIST', () => {
  it.each([
    '/api/gene?page_size=10',
    '/api/__docs__/',
    '/mcp',
    '/mcp?x=1',
    '/alb/',
    '/sitemap.xml',
    '/robots.txt',
    '/Genes?sort=symbol&app-refresh=1',
  ])('leaves %s to the server', (url) => expect(answeredByServer(url)).toBe(true));

  it.each([
    '/',
    '/API',
    '/mcp-info',
    '/Genes/ARID1B',
    '/Genes/A.B',
    '/Genes?filter=contains(any,a.xml)',
  ])('opens %s in the app', (url) => expect(answeredByServer(url)).toBe(false));
});

describe('server shell marker', () => {
  it.each(['/', '/Genes?sort=%2Bsymbol&filter=equals(a,b%20c)', '/About#citation', '/x?a=1#h'])(
    'adds and removes the marker without changing %s',
    (url) => {
      expect(answeredByServer(withServerShell(url).split('#')[0])).toBe(true);
      expect(withoutServerShell(withServerShell(url))).toBe(url);
      expect(withoutServerShell(url)).toBe(url);
    }
  );
});
