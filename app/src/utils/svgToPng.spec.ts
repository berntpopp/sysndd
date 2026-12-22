import { afterEach, describe, expect, it } from 'vitest';
import { standaloneSvgMarkup } from './svgToPng';

describe('standaloneSvgMarkup', () => {
  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('carries the font the chart has on the page', () => {
    document.body.innerHTML =
      '<style>svg { font-family: "Page Font", sans-serif; }</style>' +
      '<svg viewBox="0 0 10 10" style="width: 100%"><text>Entities</text></svg>';
    const svg = document.querySelector('svg')!;
    const parsed = new DOMParser().parseFromString(
      standaloneSvgMarkup(svg, { width: 10, height: 20 }),
      'image/svg+xml'
    ).documentElement;

    expect(parsed.getAttribute('style')).toContain('Page Font');
    expect(parsed.getAttribute('style')).toContain('height: 20px');
    expect(parsed.getAttribute('width')).toBe('10');
    // The chart on the page stays as it is.
    expect(svg.getAttribute('style')).toBe('width: 100%');
  });
});
