import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { canvasToPngBlob, getSvgSize, svgToCanvas } from '../svgToPng';

function svg(markup: string): SVGSVGElement {
  const host = document.createElement('div');
  host.innerHTML = markup;
  return host.querySelector('svg') as SVGSVGElement;
}

describe('getSvgSize', () => {
  it('prefers the viewBox, then pixel attributes, then a default', () => {
    expect(getSvgSize(svg('<svg viewBox="0 0 600 900" width="100%"></svg>'))).toEqual({
      width: 600,
      height: 900,
    });
    expect(getSvgSize(svg('<svg width="320" height="200px"></svg>'))).toEqual({
      width: 320,
      height: 200,
    });
    expect(getSvgSize(svg('<svg width="100%"></svg>'))).toEqual({ width: 760, height: 500 });
  });
});

describe('svgToCanvas', () => {
  const sources: string[] = [];
  let outcome: 'load' | 'error';

  beforeEach(() => {
    sources.length = 0;
    outcome = 'load';
    vi.stubGlobal(
      'Image',
      class {
        onload: (() => void) | null = null;
        onerror: (() => void) | null = null;
        set src(value: string) {
          sources.push(value);
          queueMicrotask(() => (outcome === 'load' ? this.onload?.() : this.onerror?.()));
        }
      }
    );
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
      fillRect: vi.fn(),
      scale: vi.fn(),
      drawImage: vi.fn(),
    } as unknown as null);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it('loads the SVG through a data: URL, the only image source the CSP allows', async () => {
    const createObjectURL = vi.fn();
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL }));

    await svgToCanvas(svg('<svg viewBox="0 0 10 10"><text>5′ µ</text></svg>'));

    expect(sources).toHaveLength(1);
    expect(sources[0]).toMatch(/^data:image\/svg\+xml/);
    expect(decodeURIComponent(sources[0])).toContain('5′ µ');
    expect(createObjectURL).not.toHaveBeenCalled();
  });

  it('keeps the aspect ratio of the chart instead of a fixed 760x500 canvas', async () => {
    const canvas = await svgToCanvas(svg('<svg viewBox="0 0 400 1000"></svg>'));
    expect([canvas.width, canvas.height]).toEqual([800, 2000]);
  });

  it('rejects when the browser refuses the image', async () => {
    outcome = 'error';
    await expect(svgToCanvas(svg('<svg viewBox="0 0 1 1"></svg>'))).rejects.toThrow(
      'could not be rendered'
    );
  });

  it('rejects when no PNG can be encoded', async () => {
    const canvas = document.createElement('canvas');
    canvas.toBlob = (callback) => callback(null);
    await expect(canvasToPngBlob(canvas)).rejects.toThrow('could not be encoded');
  });
});
