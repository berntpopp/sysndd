import { flushPromises, mount } from '@vue/test-utils';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({ saveAs: vi.fn(), makeToast: vi.fn(), svgToCanvas: vi.fn() }));

vi.mock('file-saver', () => ({ saveAs: mocks.saveAs }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: mocks.makeToast }) }));
vi.mock('@/utils/svgToPng', async (original) => ({
  ...(await original<typeof import('@/utils/svgToPng')>()),
  svgToCanvas: mocks.svgToCanvas,
  canvasToPngBlob: vi.fn(async () => new Blob(['png'], { type: 'image/png' })),
}));

import DownloadImageButtons from './DownloadImageButtons.vue';

function mountButtons() {
  return mount(DownloadImageButtons, {
    props: { svgId: 'chart', fileName: 'counts' },
    global: {
      directives: { 'b-tooltip': {} },
      stubs: {
        BButton: { template: '<button><slot /></button>' },
        BSpinner: true,
      },
    },
  });
}

describe('DownloadImageButtons', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.svgToCanvas.mockResolvedValue(document.createElement('canvas'));
  });
  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('saves a PNG of the chart', async () => {
    document.body.innerHTML = '<svg id="chart" viewBox="0 0 1 1"></svg>';
    await mountButtons().findAll('button')[0].trigger('click');
    await flushPromises();
    expect(mocks.saveAs).toHaveBeenCalledWith(expect.any(Blob), 'counts.png');
    expect(mocks.makeToast).not.toHaveBeenCalled();
  });

  it('tells the user when the PNG cannot be produced', async () => {
    document.body.innerHTML = '<svg id="chart"></svg>';
    mocks.svgToCanvas.mockRejectedValue(new Error('The chart image could not be rendered'));
    await mountButtons().findAll('button')[0].trigger('click');
    await flushPromises();
    expect(mocks.saveAs).not.toHaveBeenCalled();
    expect(mocks.makeToast).toHaveBeenCalledWith(
      expect.any(Error),
      'PNG download failed',
      'danger'
    );
  });

  it('exports the SVG inside a container that carries the id', async () => {
    document.body.innerHTML = '<div id="chart"><svg data-inner="1"></svg></div>';
    const buttons = mountButtons().findAll('button');
    await buttons[0].trigger('click');
    await flushPromises();
    expect(mocks.svgToCanvas.mock.calls[0][0].tagName.toLowerCase()).toBe('svg');

    await buttons[1].trigger('click');
    const blob = mocks.saveAs.mock.calls.at(-1)![0] as Blob;
    expect(blob.type).toContain('image/svg+xml');
    const text = await new Response(blob).text().catch(() => null);
    if (text !== null) expect(text.startsWith('<svg')).toBe(true);
  });
});
