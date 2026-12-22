// app/src/api/admin.spec.ts
//
// Vitest + MSW spec for the typed admin helpers (W3.2).

import { describe, it, expect } from 'vitest';
import { http, HttpResponse } from 'msw';

import {
  updateOntologyAsync,
  forceApplyOntology,
  updateHgncData,
  type AsyncJobAccepted,
} from './admin';
import { isApiError } from './client';
import { server } from '@/test-utils/mocks/server';

describe('api/admin — updateOntologyAsync', () => {
  it('returns the AsyncJobAccepted envelope on 202', async () => {
    const expected: AsyncJobAccepted = { job_id: 'omim-1', status: 'accepted' };
    server.use(
      http.put('/api/admin/update_ontology_async', () =>
        HttpResponse.json(expected, { status: 202 })
      )
    );
    const result = await updateOntologyAsync();
    expect(result).toEqual(expected);
  });

  it('throws AxiosError on 403 (caller is not Administrator)', async () => {
    server.use(
      http.put('/api/admin/update_ontology_async', () =>
        HttpResponse.json({ error: 'forbidden' }, { status: 403 })
      )
    );
    let caught: unknown;
    try {
      await updateOntologyAsync();
    } catch (err) {
      caught = err;
    }
    expect(isApiError(caught)).toBe(true);
    if (isApiError(caught)) {
      expect(caught.response?.status).toBe(403);
    }
  });
});

describe('api/admin — forceApplyOntology', () => {
  it('forwards blocked_job_id as a query param', async () => {
    let observedQuery: URLSearchParams | null = null;
    const expected: AsyncJobAccepted = { job_id: 'force-1', status: 'accepted' };
    server.use(
      http.put('/api/admin/force_apply_ontology', ({ request }) => {
        observedQuery = new URL(request.url).searchParams;
        return HttpResponse.json(expected, { status: 202 });
      })
    );

    const result = await forceApplyOntology({ blocked_job_id: 'omim-blocked-1' });
    expect(observedQuery).not.toBeNull();
    const q = observedQuery as unknown as URLSearchParams;
    expect(q.get('blocked_job_id')).toBe('omim-blocked-1');
    expect(result.job_id).toBe('force-1');
  });

  it('throws AxiosError on 410 (pending CSV expired)', async () => {
    server.use(
      http.put('/api/admin/force_apply_ontology', () =>
        HttpResponse.json({ error: 'stale' }, { status: 410 })
      )
    );
    await expect(forceApplyOntology({ blocked_job_id: 'omim-blocked-1' })).rejects.toThrow();
  });
});

describe('api/admin — updateHgncData', () => {
  it('returns success envelope on 200', async () => {
    server.use(
      http.put('/api/admin/update_hgnc_data', () =>
        HttpResponse.json({ status: 'Success', message: 'HGNC data update process completed.' })
      )
    );
    const result = await updateHgncData();
    expect(result.status).toBe('Success');
  });
});
