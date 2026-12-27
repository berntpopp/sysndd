import { http, HttpResponse } from 'msw';
import { describe, expect, it } from 'vitest';
import { server } from '@/test-utils/mocks/server';
import { fetchPubtatorStats } from './useAnnotationsApi';

const withTotal = (totalItems: number) => HttpResponse.json({ data: [], meta: [{ totalItems }] });

describe('fetchPubtatorStats', () => {
  it('counts the novel genes with a filter the API can parse', async () => {
    server.use(
      http.get('/api/publication/pubtator/table', () => withTotal(100)),
      http.get('/api/publication/pubtator/genes', ({ request }) => {
        const filter = new URL(request.url).searchParams.get('filter');
        if (filter === null) return withTotal(50);
        return filter === 'equals(is_novel,1)'
          ? withTotal(7)
          : HttpResponse.json({ title: 'Bad Request' }, { status: 400 });
      })
    );

    expect(await fetchPubtatorStats()).toEqual({
      publication_count: 100,
      gene_count: 50,
      novel_count: 7,
    });
  });
});
