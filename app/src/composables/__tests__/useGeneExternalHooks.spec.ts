import { setActivePinia, createPinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { http, HttpResponse } from 'msw';
import { defineComponent, h, nextTick } from 'vue';
import { mount } from '@vue/test-utils';
import { server } from '@/test-utils/mocks/server';
import { useGeneClinVar } from '../useGeneClinVar';
import { useGeneClinVarCounts } from '../useGeneClinVarCounts';
import { useGeneAlphaFold } from '../useGeneAlphaFold';
import { useGeneEnsemblStructure } from '../useGeneEnsemblStructure';
import { useGeneUniProt } from '../useGeneUniProt';
import { useGeneMGI } from '../useGeneMGI';
import { useGeneRGD } from '../useGeneRGD';
import { useGeneRecord } from '../useGeneRecord';

function mountHook<T>(useHook: (s: string) => T, symbol: string) {
  const Comp = defineComponent({
    setup() {
      const r = useHook(symbol);
      return { r };
    },
    render() {
      return h('div');
    },
  });
  return mount(Comp);
}

describe('per-source gene external hooks', () => {
  beforeEach(() => setActivePinia(createPinia()));
  afterEach(() => server.resetHandlers());

  it('useGeneClinVar fetches ClinVar variants', async () => {
    server.use(
      http.get('*/api/external/gnomad/variants/GRIN2B', () =>
        HttpResponse.json({
          source: 'gnomad',
          gene_symbol: 'GRIN2B',
          variants: [{ id: 'V1' }],
          variant_count: 1,
        })
      )
    );
    const w = mountHook(useGeneClinVar, 'GRIN2B');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.data.value).toEqual([{ id: 'V1' }]);
  });

  it('useGeneClinVar treats 404 as no-data, not error', async () => {
    server.use(
      http.get('*/api/external/gnomad/variants/UNKNOWN', () =>
        HttpResponse.json({}, { status: 404 })
      )
    );
    const w = mountHook(useGeneClinVar, 'UNKNOWN');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.error.value).toBeNull();
    expect((w.vm as any).r.data.value).toBeNull();
  });

  it('useGeneAlphaFold treats found:false as no-data', async () => {
    server.use(
      http.get('*/api/external/alphafold/structure/UNKNOWN', () =>
        HttpResponse.json({ found: false })
      )
    );
    const w = mountHook(useGeneAlphaFold, 'UNKNOWN');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.error.value).toBeNull();
    expect((w.vm as any).r.data.value).toBeNull();
  });

  it('useGeneUniProt returns the domains payload on 200', async () => {
    server.use(
      http.get('*/api/external/uniprot/domains/GRIN2B', () =>
        HttpResponse.json({ domains: [{ name: 'D1', start: 1, end: 50 }] })
      )
    );
    const w = mountHook(useGeneUniProt, 'GRIN2B');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.data.value?.domains?.length).toBe(1);
  });

  it('useGeneMGI returns the phenotypes payload', async () => {
    server.use(
      http.get('*/api/external/mgi/phenotypes/GRIN2B', () =>
        HttpResponse.json({ source: 'mgi', phenotypes: [{ id: 'M1' }], counts: { high: 5 } })
      )
    );
    const w = mountHook(useGeneMGI, 'GRIN2B');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.data.value).toMatchObject({ phenotypes: [{ id: 'M1' }] });
  });

  it('useGeneRGD returns the phenotypes payload', async () => {
    server.use(
      http.get('*/api/external/rgd/phenotypes/GRIN2B', () =>
        HttpResponse.json({ source: 'rgd', phenotypes: [] })
      )
    );
    const w = mountHook(useGeneRGD, 'GRIN2B');
    await nextTick();
    await new Promise((r) => setTimeout(r, 10));
    expect((w.vm as any).r.data.value).toMatchObject({ phenotypes: [] });
  });

  // The page tells "no data" from "could not load" by these two states.
  it.each([
    ['ClinVar', useGeneClinVar],
    ['AlphaFold', useGeneAlphaFold],
    ['UniProt', useGeneUniProt],
    ['Ensembl', useGeneEnsemblStructure],
    ['MGI', useGeneMGI],
    ['RGD', useGeneRGD],
  ])('%s: a 404 is "no data", a 503 is an error', async (_name, useHook) => {
    server.use(
      http.get('*/api/external/:source/:kind/:symbol', ({ params }) =>
        HttpResponse.json({}, { status: params.symbol === 'UNKNOWN' ? 404 : 503 })
      )
    );
    const missing = (mountHook(useHook as never, 'UNKNOWN').vm as any).r;
    const outage = (mountHook(useHook as never, 'GRIN2B').vm as any).r;
    await vi.waitFor(() => expect(outage.error.value).not.toBeNull());
    await vi.waitFor(() => expect(missing.loading.value).toBe(false));
    expect(missing.error.value).toBeNull();
    expect(missing.data.value).toBeNull();
  });

  // Read as empty, such an answer would claim "0 variants" for an outage.
  it.each([
    ['ClinVar', useGeneClinVar],
    ['ClinVar counts', useGeneClinVarCounts],
    ['AlphaFold', useGeneAlphaFold],
    ['UniProt', useGeneUniProt],
    ['Ensembl', useGeneEnsemblStructure],
    ['MGI', useGeneMGI],
    ['RGD', useGeneRGD],
    ['gene record', useGeneRecord],
  ])('%s: a 200 without the expected data is an error', async (_name, useHook) => {
    server.use(
      http.get('*/api/*', ({ request }) =>
        request.url.includes('HTML') ? HttpResponse.html('<html></html>') : HttpResponse.json({})
      )
    );
    const page = (mountHook(useHook as never, 'HTML').vm as any).r;
    const empty = (mountHook(useHook as never, 'EMPTY').vm as any).r;
    await vi.waitFor(() =>
      expect([page.loading.value, empty.loading.value]).toEqual([false, false])
    );
    expect(page.error.value).not.toBeNull();
    expect(empty.error.value).not.toBeNull();
    expect([page.data.value, empty.data.value]).toEqual([null, null]);
  });
});
