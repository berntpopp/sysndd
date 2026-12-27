import { afterEach, describe, expect, it, vi } from 'vitest';
import { downloadBlob } from './downloadBlob';

describe('downloadBlob', () => {
  afterEach(() => vi.restoreAllMocks());

  it('saves the blob and releases the link and the object URL', () => {
    const blob = new Blob(['x']);
    const createObjectURL = vi.spyOn(window.URL, 'createObjectURL').mockReturnValue('blob:one');
    const revokeObjectURL = vi.spyOn(window.URL, 'revokeObjectURL').mockReturnValue(undefined);
    const clicked: HTMLAnchorElement[] = [];
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (
      this: HTMLAnchorElement
    ) {
      clicked.push(this);
      expect(document.body.contains(this)).toBe(true);
      expect(revokeObjectURL).not.toHaveBeenCalled();
    });

    downloadBlob(blob, 'genes.xlsx');

    expect(createObjectURL).toHaveBeenCalledWith(blob);
    expect(clicked[0].href).toBe('blob:one');
    expect(clicked[0].getAttribute('download')).toBe('genes.xlsx');
    expect(document.querySelector('a[download]')).toBeNull();
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:one');
  });

  it('releases both even when the click fails', () => {
    vi.spyOn(window.URL, 'createObjectURL').mockReturnValue('blob:two');
    const revokeObjectURL = vi.spyOn(window.URL, 'revokeObjectURL').mockReturnValue(undefined);
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {
      throw new Error('blocked');
    });

    expect(() => downloadBlob(new Blob([]), 'x')).toThrow('blocked');
    expect(document.querySelector('a[download]')).toBeNull();
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:two');
  });
});
