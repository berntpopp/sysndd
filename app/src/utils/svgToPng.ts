// app/src/utils/svgToPng.ts

/**
 * Rasterise an on-page SVG to a canvas.
 *
 * The SVG is loaded through a `data:` URL on purpose: the production
 * Content-Security-Policy allows `img-src 'self' data:` and nothing else, so
 * an `<img>` pointing at a `blob:` URL never loads there.
 */

export interface SvgSize {
  width: number;
  height: number;
}

export interface SvgToCanvasOptions {
  /** Output size in SVG user units. Defaults to the SVG's own size. */
  size?: SvgSize;
  /** Pixels per user unit; 2 keeps text sharp on high-density screens. */
  scale?: number;
}

const FALLBACK_SIZE: SvgSize = { width: 760, height: 500 };

/** The SVG's intrinsic size: viewBox first, then width/height, then layout. */
export function getSvgSize(svg: SVGSVGElement): SvgSize {
  const viewBox = (svg.getAttribute('viewBox') ?? '')
    .trim()
    .split(/[\s,]+/)
    .map(Number);
  if (viewBox.length === 4 && viewBox[2] > 0 && viewBox[3] > 0) {
    return { width: viewBox[2], height: viewBox[3] };
  }

  const attribute = (name: string): number => {
    const value = svg.getAttribute(name) ?? '';
    return /^[\d.]+(px)?$/.test(value) ? parseFloat(value) : 0;
  };
  const width = attribute('width');
  const height = attribute('height');
  if (width > 0 && height > 0) return { width, height };

  const rect = svg.getBoundingClientRect();
  return rect.width > 0 && rect.height > 0
    ? { width: rect.width, height: rect.height }
    : { ...FALLBACK_SIZE };
}

/**
 * Markup of an on-page SVG that looks the same outside the page: the font is
 * inherited from the page there, so the exported file has to carry it.
 */
export function standaloneSvgMarkup(svg: SVGSVGElement, size?: SvgSize): string {
  const clone = svg.cloneNode(true) as SVGSVGElement;
  clone.style.fontFamily = getComputedStyle(svg).fontFamily;
  if (size) {
    clone.setAttribute('width', String(size.width));
    clone.setAttribute('height', String(size.height));
    // Responsive SVGs carry inline CSS sizes, which would override the attributes.
    clone.style.width = `${size.width}px`;
    clone.style.height = `${size.height}px`;
  }
  return new XMLSerializer().serializeToString(clone);
}

/**
 * Draw `svg` on a white canvas. Rejects when the browser cannot load the image
 * or provide a 2D context, so callers can tell the user instead of doing nothing.
 */
export async function svgToCanvas(
  svg: SVGSVGElement,
  { size = getSvgSize(svg), scale = 2 }: SvgToCanvasOptions = {}
): Promise<HTMLCanvasElement> {
  const markup = standaloneSvgMarkup(svg, size);
  const image = new Image();
  await new Promise<void>((resolve, reject) => {
    image.onload = () => resolve();
    image.onerror = () => reject(new Error('The chart image could not be rendered'));
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(markup)}`;
  });

  const canvas = document.createElement('canvas');
  canvas.width = Math.round(size.width * scale);
  canvas.height = Math.round(size.height * scale);
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Canvas rendering is not available');

  context.fillStyle = '#ffffff';
  context.fillRect(0, 0, canvas.width, canvas.height);
  context.scale(scale, scale);
  context.drawImage(image, 0, 0, size.width, size.height);
  return canvas;
}

/** PNG blob of a canvas; rejects when the browser cannot encode it. */
export function canvasToPngBlob(canvas: HTMLCanvasElement): Promise<Blob> {
  return new Promise((resolve, reject) => {
    canvas.toBlob(
      (blob) => (blob ? resolve(blob) : reject(new Error('The PNG could not be encoded'))),
      'image/png'
    );
  });
}
