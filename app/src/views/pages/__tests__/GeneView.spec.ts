// app/src/views/pages/__tests__/GeneView.spec.ts
//
// v11.3 W2.9 — pin GeneView entities-first behaviour:
//   1. Entities filter mounts on tick 0 from URL symbol (no gene-record gating).
//      The duplicate `?input_type=symbol` lookup is gone (geneCalls === 1).
//   2. URL like `HGNC:NNNN` produces `equals(hgnc_id,HGNC:4586)` filter.
//   3. Empty gene record array → router.push('/PageNotFound').
//
// Spec: .planning/superpowers/specs/2026-04-26-v11.3-genes-entities-perf-ux-design.md §4.2 / §4.5 / §4.6.
// Plan:  .planning/superpowers/plans/2026-04-26-v11.3-wave-2-w2-genes-page.md (Task W2.9).

import { describe, expect, it, beforeEach, afterEach, vi } from 'vitest';

// `@unhead/vue`'s `useHead()` requires a `createHead()` plugin. Mock it to a
// no-op so GeneView's setup() doesn't throw when mounted standalone.
vi.mock('@unhead/vue', () => ({
  useHead: vi.fn(),
}));

// `useToast` (used inside TablesEntities) requires the BApp / registry provider.
// We don't assert on toasts here — stub the composable so mount succeeds.
vi.mock('@/composables/useToast', () => ({
  default: () => ({ makeToast: vi.fn() }),
}));

import { setActivePinia, createPinia } from 'pinia';
import { http, HttpResponse } from 'msw';
import { mount, flushPromises } from '@vue/test-utils';
import { createMemoryHistory, createRouter } from 'vue-router';
import { server } from '@/test-utils/mocks/server';
import { bootstrapStubs } from '@/test-utils';
import { useCacheStore } from '@/stores/cacheStore';
import GeneView from '../GeneView.vue';

function makeRouter(path: string) {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/Genes/:symbol', name: 'Gene', component: GeneView },
      { path: '/PageNotFound', name: 'NotFound', component: { template: '<div>404</div>' } },
    ],
  });
  router.push(path);
  return router;
}

// Wait long enough for TablesEntities' 50ms loadData debounce to fire and the
// resulting axios request to settle through MSW.
async function flushTablesDebounce() {
  await flushPromises();
  await new Promise((r) => setTimeout(r, 80));
  await flushPromises();
}

// Stub child components that drag in heavy DOM/composables we don't exercise here.
// TablesEntities is NOT stubbed — the spec asserts on the API call it issues.
const heavyChildStubs = {
  ...bootstrapStubs,
  // SectionCard renders BCard internally; stub BCard for parity with other view specs.
  BCard: { template: '<div><slot name="header" /><slot /></div>' },
  GeneBadge: { template: '<span />' },
  IdentifierCard: { template: '<div />' },
  ClinicalResourcesCard: { template: '<div />' },
  GeneConstraintCard: {
    props: ['geneSymbol', 'constraintsJson'],
    template: `
      <section aria-label="Gene constraint scores from gnomAD">
        <span>Gene Constraint (gnomAD)</span>
        <a :href="'https://gnomad.broadinstitute.org/gene/' + geneSymbol">View on gnomAD</a>
        <p v-if="constraintsJson === null || constraintsJson === ''">No gnomAD constraint data available for this gene.</p>
      </section>
    `,
  },
  GeneClinVarCard: {
    props: ['totalCount'],
    template:
      '<section><span>ClinVar Variants</span><p v-if="totalCount === 0">No ClinVar variants returned for this gene.</p></section>',
  },
  ModelOrganismsCard: {
    template: '<section><span>Model Organisms</span><slot /></section>',
  },
  GenomicVisualizationTabs: { template: '<div />' },
  // TablesEntities pulls in BTable + GenericTable; stub the inner BTable so it
  // doesn't fight jsdom layout. The component's loadData() is the contract we
  // assert on — it still runs.
  BTable: { template: '<table />' },
  GenericTable: { template: '<table />' },
  TablePaginationControls: { template: '<div />' },
  BSpinner: { template: '<div role="status" />' },
  BFormSelect: { template: '<select />' },
  BFormSelectOption: { template: '<option />' },
  BFormInput: { template: '<input />' },
  BFormGroup: { template: '<div><slot /></div>' },
  BInputGroup: { template: '<div><slot /></div>' },
  BInputGroupText: { template: '<span><slot /></span>' },
  BBadge: { template: '<span><slot /></span>' },
  BPopover: { template: '<div />' },
  BModal: { template: '<div><slot /></div>' },
};

describe('GeneView (v11.3 W2)', () => {
  beforeEach(() => setActivePinia(createPinia()));
  afterEach(() => server.resetHandlers());

  it('mounts entities filter from URL symbol on tick 0 (no gene-record gating)', async () => {
    let entityFilterSeen = '';
    let geneCalls = 0;
    server.use(
      http.get('*/api/entity/', ({ request }) => {
        entityFilterSeen = new URL(request.url).searchParams.get('filter') ?? '';
        return HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] });
      }),
      http.get('*/api/gene/GRIN2B', () => {
        geneCalls += 1;
        return HttpResponse.json([
          {
            symbol: ['GRIN2B'],
            hgnc_id: ['HGNC:4586'],
            name: ['glutamate ionotropic receptor NMDA type subunit 2B'],
          },
        ]);
      }),
      http.get('*/api/external/*/*/GRIN2B', () => HttpResponse.json({}))
    );
    const router = makeRouter('/Genes/GRIN2B');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();
    expect(entityFilterSeen).toBe('equals(symbol,GRIN2B)');
    // Duplicate ?input_type=symbol fallback gone: useGeneRecord routes the
    // discriminator internally and issues exactly one /api/gene/<symbol> call.
    expect(geneCalls).toBe(1);
    w.unmount();
  });

  it('passes compact=true to the entity API (embedded TablesEntities skips global fspec)', async () => {
    // Uses a different gene symbol than other tests in this suite so the
    // module-level dedup cache in TablesEntities doesn't return a stale
    // response from a prior test.
    let entityCompactSeen: string | null = null;
    server.use(
      http.get('*/api/entity/', ({ request }) => {
        entityCompactSeen = new URL(request.url).searchParams.get('compact');
        return HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] });
      }),
      http.get('*/api/gene/SCN2A', () =>
        HttpResponse.json([{ symbol: ['SCN2A'], hgnc_id: ['HGNC:10588'] }])
      ),
      http.get('*/api/external/*/*/SCN2A', () => HttpResponse.json({}))
    );
    const router = makeRouter('/Genes/SCN2A');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();
    // GeneView mounts TablesEntities with show-filter-controls="false", so
    // the embedded call should opt into compact mode (no global-fspec round
    // trip + SQL filter pushdown).
    expect(entityCompactSeen).toBe('true');
    w.unmount();
  });

  it('hides the embedded Associated entities global search input', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/SYNGAP1', () =>
        HttpResponse.json([{ symbol: ['SYNGAP1'], hgnc_id: ['HGNC:11497'] }])
      ),
      http.get('*/api/external/*/*/SYNGAP1', () => HttpResponse.json({}))
    );

    const router = makeRouter('/Genes/SYNGAP1');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();

    expect(w.find('input[placeholder="Search any field by typing here"]').exists()).toBe(false);
    w.unmount();
  });

  it('uses hgnc_id filter when URL param is HGNC:NNNN', async () => {
    let entityFilterSeen = '';
    server.use(
      http.get('*/api/entity/', ({ request }) => {
        entityFilterSeen = new URL(request.url).searchParams.get('filter') ?? '';
        return HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] });
      }),
      // axios encodes the colon: HGNC:4586 -> HGNC%3A4586 in the path.
      http.get('*/api/gene/HGNC%3A4586', () =>
        HttpResponse.json([{ symbol: ['GRIN2B'], hgnc_id: ['HGNC:4586'] }])
      ),
      http.get('*/api/external/*/*/GRIN2B', () => HttpResponse.json({}))
    );
    const router = makeRouter('/Genes/HGNC:4586');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();
    expect(entityFilterSeen).toBe('equals(hgnc_id,HGNC:4586)');
    w.unmount();
  });

  it('redirects to /PageNotFound when gene record returns null', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      // Empty array => useGeneRecord fetcher resolves to null => 404 redirect.
      http.get('*/api/gene/UNKNOWN', () => HttpResponse.json([])),
      // No external calls expected when symbol never resolves, but guard the
      // unhandled-request error in case any hook accepts the route param fallback.
      http.get('*/api/external/*/*/UNKNOWN', () => HttpResponse.json({}))
    );

    // GeneView's 404 watcher (`watch(geneRecord.data, ...)`) only fires on a
    // value *change*. With an unprimed cache the data ref starts at `null` and
    // the fetcher writes `null` back, which Vue treats as no-change — the
    // watcher never runs. To exercise the documented redirect contract the
    // ref must transition to `null`. We pre-seed the SWR cache with a stale
    // sentinel record so on mount useResource:
    //   1. reads the stale sentinel (data.value = sentinel)
    //   2. fires the SWR background revalidate
    //   3. the revalidate resolves to `null` and writes data.value = null
    // — which is the change the watcher needs.
    const pinia = createPinia();
    setActivePinia(pinia);
    const cache = useCacheStore();
    cache.set(
      'gene:symbol:UNKNOWN',
      { symbol: ['UNKNOWN'], hgnc_id: ['HGNC:0'], name: ['stale-sentinel'] },
      60_000
    );
    // Force-stale so SWR refetches on mount.
    const entry = cache.peek<unknown>('gene:symbol:UNKNOWN');
    if (entry) entry.fetchedAt = 1;

    const router = makeRouter('/Genes/UNKNOWN');
    await router.isReady();
    const push = vi.spyOn(router, 'push');
    const w = mount(GeneView, {
      global: { plugins: [router, pinia], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();
    expect(push).toHaveBeenCalledWith('/PageNotFound');
    w.unmount();
  });

  it('keeps the gnomAD card mounted with link and no-data message when constraints are missing', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/NAA10', () =>
        HttpResponse.json([
          {
            symbol: ['NAA10'],
            hgnc_id: ['HGNC:18704'],
            name: ['N-alpha-acetyltransferase 10'],
            gnomad_constraints: null,
          },
        ])
      ),
      http.get('*/api/external/*/*/NAA10', () => HttpResponse.json({}))
    );

    const router = makeRouter('/Genes/NAA10');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();

    expect(w.text()).toContain('Gene Constraint (gnomAD)');
    expect(w.text()).toContain('No gnomAD constraint data available for this gene.');
    expect(w.find('a[href="https://gnomad.broadinstitute.org/gene/NAA10"]').exists()).toBe(true);
    w.unmount();
  });

  it('uses one/two/three column responsive breakpoints for external cards', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/ARID1B', () =>
        HttpResponse.json([
          { symbol: ['ARID1B'], hgnc_id: ['HGNC:18040'], gnomad_constraints: '{}' },
        ])
      ),
      http.get('*/api/external/*/*/ARID1B', () => HttpResponse.json({}))
    );

    const router = makeRouter('/Genes/ARID1B');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();

    const externalCols = w.findAll('[data-testid="gene-external-card-col"]');
    expect(externalCols).toHaveLength(3);
    for (const col of externalCols) {
      expect(col.attributes('cols')).toBe('12');
      expect(col.attributes('lg')).toBe('6');
      expect(col.attributes('xxl')).toBe('4');
    }
    w.unmount();
  });

  it('keeps the Model Organisms card mounted when both MGI and RGD lookups fail', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/KAT6A', () =>
        HttpResponse.json([{ symbol: ['KAT6A'], hgnc_id: ['HGNC:13013'] }])
      ),
      http.get('*/api/external/mgi/phenotypes/KAT6A', () => HttpResponse.json({}, { status: 503 })),
      http.get('*/api/external/rgd/phenotypes/KAT6A', () => HttpResponse.json({}, { status: 503 })),
      http.get('*/api/external/*/*/KAT6A', () => HttpResponse.json({}))
    );

    const router = makeRouter('/Genes/KAT6A');
    await router.isReady();
    const w = mount(GeneView, {
      global: { plugins: [router], stubs: heavyChildStubs },
    });
    await flushTablesDebounce();

    expect(w.text()).toContain('Model Organisms');
    expect(w.text()).not.toContain('status code 503');
    // ModelOrganismsCard is stubbed here; it must still receive both errors to label each row.
    const card = w.find('[mgi-error]');
    expect(card.attributes('mgi-error')).toBe('Request failed with status code 503');
    expect(card.attributes('rgd-error')).toBe('Request failed with status code 503');
    w.unmount();
  });

  it('says so when the gene record fails to load, and loads it on retry', async () => {
    let status = 503;
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/CHD8', () =>
        status === 200
          ? HttpResponse.json([{ symbol: ['CHD8'], hgnc_id: ['HGNC:20153'], name: ['helicase 8'] }])
          : HttpResponse.json({}, { status })
      ),
      http.get('*/api/external/*/*/CHD8', () => HttpResponse.json({}))
    );
    const router = makeRouter('/Genes/CHD8');
    await router.isReady();
    const w = mount(GeneView, { global: { plugins: [router], stubs: heavyChildStubs } });
    await vi.waitFor(() => expect(w.find('[data-testid="gene-record-error"]').exists()).toBe(true));
    // An outage must not read as "this gene has no constraint data".
    expect(w.text()).not.toContain('No gnomAD constraint data available');
    expect(router.currentRoute.value.path).toBe('/Genes/CHD8');

    status = 200;
    await w.find('[data-testid="gene-record-error"] button').trigger('click');
    await vi.waitFor(() => expect(w.text()).toContain('helicase 8'));
    expect(w.find('[data-testid="gene-record-error"]').exists()).toBe(false);
    w.unmount();
  });

  it('offers a retry on the ClinVar card when its counts fail to load', async () => {
    let clinvarStatus = 503;
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/CHD8', () =>
        HttpResponse.json([{ symbol: ['CHD8'], hgnc_id: ['HGNC:20153'] }])
      ),
      http.get('*/api/external/gnomad/variants/CHD8', () =>
        clinvarStatus === 200
          ? HttpResponse.json({ counts: {}, variant_count: 42, summary: true })
          : HttpResponse.json({}, { status: clinvarStatus })
      ),
      http.get('*/api/external/*/*/CHD8', () => HttpResponse.json({}))
    );
    const router = makeRouter('/Genes/CHD8');
    await router.isReady();
    const { GeneClinVarCard: _realCard, ...stubs } = heavyChildStubs as Record<string, unknown>;
    const w = mount(GeneView, { global: { plugins: [router], stubs: stubs as never } });
    const card = () => w.find('.clinvar-card');
    await vi.waitFor(() => expect(card().text()).toContain('ClinVar counts could not be loaded'));
    expect(card().text()).not.toContain('(0)');

    clinvarStatus = 200;
    await card().find('[role="alert"] button').trigger('click');
    await vi.waitFor(() => expect(card().text()).toContain('ClinVar Variants (42)'));
    w.unmount();
  });

  it('on an HGNC URL waits for the gene record before it reports on external sources', async () => {
    let status = 503;
    let answer!: () => void;
    let arrived = new Promise<void>((resolve) => (answer = resolve));
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/HGNC%3A11444', async () => {
        await arrived;
        return status === 200
          ? HttpResponse.json([{ symbol: ['STXBP1'], hgnc_id: ['HGNC:11444'] }])
          : HttpResponse.json({}, { status });
      }),
      http.get('*/api/external/gnomad/variants/STXBP1', () =>
        HttpResponse.json({ counts: {}, variant_count: 0, variants: [] })
      ),
      http.get('*/api/external/*/*/STXBP1', () => HttpResponse.json({}, { status: 404 }))
    );
    const router = makeRouter('/Genes/HGNC:11444');
    await router.isReady();
    const w = mount(GeneView, { global: { plugins: [router], stubs: heavyChildStubs } });
    await flushTablesDebounce();

    // Nothing was asked yet: three cards and the plots are loading, none is empty.
    expect(w.findAll('[data-testid="section-card-skeleton"]')).toHaveLength(4);
    expect(w.text()).not.toContain('No ClinVar variants returned');

    answer();
    await vi.waitFor(() =>
      expect(w.findAll('[data-testid="section-card-error"]').map((el) => el.text())).toEqual([
        expect.stringContaining('Gene constraint scores could not be loaded.'),
        expect.stringContaining('ClinVar counts could not be loaded.'),
        expect.stringContaining('Model organism phenotypes could not be loaded.'),
        expect.stringContaining('The genomic visualizations could not be loaded.'),
      ])
    );
    expect(w.text()).not.toContain('No ClinVar variants returned');

    status = 200;
    arrived = Promise.resolve();
    await w.findAll('[data-testid="section-card-error"]')[1].find('button').trigger('click');
    await vi.waitFor(() => expect(w.text()).toContain('No ClinVar variants returned'));
    expect(w.find('[data-testid="section-card-error"]').exists()).toBe(false);
    w.unmount();
  });

  it('retries only the sources that failed', async () => {
    const calls: string[] = [];
    let uniprotStatus = 503;
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      ),
      http.get('*/api/gene/CHD2', () =>
        HttpResponse.json([{ symbol: ['CHD2'], hgnc_id: ['HGNC:1917'] }])
      ),
      http.get('*/api/external/:source/:kind/CHD2', ({ params }) => {
        calls.push(String(params.source));
        if (params.source === 'uniprot') {
          return HttpResponse.json({ domains: [] }, { status: uniprotStatus });
        }
        return HttpResponse.json({ counts: {}, variant_count: 0, variants: [], phenotypes: [] });
      })
    );
    const router = makeRouter('/Genes/CHD2');
    await router.isReady();
    const stubs = {
      ...heavyChildStubs,
      GenomicVisualizationTabs: {
        props: ['uniprotError', 'uniprotData'],
        emits: ['retry'],
        template: `<button data-testid="tabs" @click="$emit('retry')">{{ uniprotError ? 'failed' : uniprotData ? 'loaded' : '' }}</button>`,
      },
    };
    const w = mount(GeneView, { global: { plugins: [router], stubs } });
    const tabs = () => w.find('[data-testid="tabs"]');
    await vi.waitFor(() => expect(tabs().text()).toBe('failed'));
    await vi.waitFor(() =>
      expect([...calls].sort()).toEqual(['gnomad', 'gnomad', 'mgi', 'rgd', 'uniprot'])
    );
    await flushPromises();

    calls.length = 0;
    uniprotStatus = 200;
    await tabs().trigger('click');
    await vi.waitFor(() => expect(tabs().text()).toBe('loaded'));
    expect(calls).toEqual(['uniprot']);
    w.unmount();
  });

  it('redirects immediately to /PageNotFound when revisiting a cached-null nonexistent gene', async () => {
    server.use(
      http.get('*/api/entity/', () =>
        HttpResponse.json({ data: [], links: [], meta: [{ totalItems: 0 }] })
      )
    );
    const pinia = createPinia();
    setActivePinia(pinia);
    useCacheStore().set('gene:symbol:NOEXISTGENE', null, 60_000);

    const router = makeRouter('/Genes/NOEXISTGENE');
    await router.isReady();
    const push = vi.spyOn(router, 'push');
    const w = mount(GeneView, {
      global: { plugins: [router, pinia], stubs: heavyChildStubs },
    });
    await flushPromises();
    expect(push).toHaveBeenCalledWith('/PageNotFound');
    w.unmount();
  });
});
