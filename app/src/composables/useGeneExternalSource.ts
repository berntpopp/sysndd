// app/src/composables/useGeneExternalSource.ts
import { computed, isRef, type ComputedRef, type Ref } from 'vue';
import { isApiError } from '@/api/client';
import { useResource, type ResourceState } from './useResource';

export type GeneSymbolInput = string | Ref<string | null> | ComputedRef<string | null>;

/**
 * Shared base of the per-source gene page hooks (gnomAD, UniProt, AlphaFold, ...).
 *
 * `data` is null when the provider does not know the gene (404 or `found: false`),
 * while an outage ends up in `error`, so a page can tell "no data" from "could not
 * load". An answer without the field the page reads, such as an HTML error page or
 * `{}`, is an outage too: shown as empty it would claim "0 variants". A null symbol
 * fetches nothing.
 *
 * @param source - Cache key prefix, unique per source and payload shape
 * @param symbol - Gene symbol
 * @param fetchSource - Typed client call for one symbol
 * @param read - Takes the data out of an answer; undefined when its required field is missing
 */
export function useGeneExternalSource<P extends object, T extends object>(
  source: string,
  symbol: GeneSymbolInput,
  fetchSource: (symbol: string, signal: AbortSignal) => Promise<P>,
  read: (payload: P) => T | undefined
): ResourceState<T | null> {
  const symbolRef = computed(() => (isRef(symbol) ? symbol.value : symbol) || null);

  return useResource<T | null>(
    computed(() => (symbolRef.value ? `${source}:${symbolRef.value}` : null)),
    async (signal) => {
      try {
        const payload = await fetchSource(symbolRef.value!, signal);
        if ((payload as { found?: boolean } | null)?.found === false) return null;
        const data = payload ? read(payload) : undefined;
        if (!data) throw new Error(`Unexpected ${source} answer for ${symbolRef.value}`);
        return data;
      } catch (err) {
        if (isApiError(err) && err.response?.status === 404) return null;
        throw err;
      }
    },
    { ttlMs: 5 * 60_000 }
  );
}
