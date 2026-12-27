<!-- views/admin/ManageLLM.vue -->
<template>
  <AuthenticatedPageShell
    title="LLM Administration"
    description="Configure the summary model, review cached cluster summaries and regenerate them."
    content-class="authenticated-route-content"
    full-width
  >
    <BContainer fluid class="p-0">
      <AdminOperationPanel
        title="LLM Configuration"
        :meta="config ? (config.gemini_configured ? config.current_model : 'Not configured') : null"
        icon="bi-cpu"
      >
        <template #actions>
          <BButton variant="outline-primary" size="sm" :disabled="loading" @click="refreshAll">
            <BSpinner v-if="showLoading" small class="me-1" />
            Refresh
          </BButton>
        </template>

        <!-- Tab Navigation (WAI-ARIA tablist) -->
        <nav
          class="nav nav-pills admin-tabs mb-3"
          role="tablist"
          aria-label="LLM administration sections"
        >
          <RouterLink
            v-for="tab in tabs"
            :id="`llm-tab-${tab.id}`"
            :key="tab.id"
            :to="{ path: '/ManageLLM', hash: tab.hash }"
            class="nav-link"
            role="tab"
            :class="{ active: activeTab === tab.id }"
            :aria-selected="activeTab === tab.id ? 'true' : 'false'"
            :aria-controls="tab.id"
            :aria-current="activeTab === tab.id ? 'page' : undefined"
            @click="setActiveTab(tab.id)"
          >
            {{ tab.label }}
          </RouterLink>
        </nav>

        <section
          v-show="activeTab === 'overview'"
          id="overview"
          role="tabpanel"
          aria-labelledby="llm-tab-overview"
          tabindex="0"
        >
          <LlmOverviewPanel
            :config="config"
            :cache-stats="cacheStats"
            :loading="loading"
            :overview-description="overviewDescription"
            :cache-health-label="cacheHealthLabel"
            :cache-summary-rows="cacheSummaryRows"
            :regeneration-feedback="regenerationFeedback"
            :regeneration-feedback-variant="regenerationFeedbackVariant"
            :regeneration-feedback-icon="regenerationFeedbackIcon"
            :is-any-regeneration-loading="isAnyRegenerationLoading"
            :visible-regeneration-jobs="visibleRegenerationJobs"
            :functional-regeneration-job="functionalRegenerationJob"
            :phenotype-regeneration-job="phenotypeRegenerationJob"
            @regenerate="handleRegenerate"
            @open-regenerate-modal="showRegenerateModal = true"
          />
        </section>

        <!-- Configuration Tab -->
        <section
          v-show="activeTab === 'configuration'"
          id="configuration"
          role="tabpanel"
          aria-labelledby="llm-tab-configuration"
          tabindex="0"
        >
          <LlmConfigPanel
            :config="config"
            :loading="loading"
            @update-model="handleModelUpdate"
            @reset-model="handleModelReset"
          />
        </section>

        <!-- Prompts Tab -->
        <section
          v-show="activeTab === 'prompts'"
          id="prompts"
          role="tabpanel"
          aria-labelledby="llm-tab-prompts"
          tabindex="0"
        >
          <LlmPromptViewer :prompts="prompts" />
        </section>

        <!-- Cache Tab -->
        <section
          v-show="activeTab === 'cache'"
          id="cache"
          role="tabpanel"
          aria-labelledby="llm-tab-cache"
          tabindex="0"
        >
          <LlmCacheManager
            :stats="cacheStats"
            @clear="handleCacheClear"
            @validate="handleValidate"
            @regenerate="handleRegenerate"
          />
        </section>

        <!-- Logs Tab -->
        <section
          v-show="activeTab === 'logs'"
          id="logs"
          role="tabpanel"
          aria-labelledby="llm-tab-logs"
          tabindex="0"
        >
          <LlmLogViewer />
        </section>
      </AdminOperationPanel>

      <!-- Forced regeneration. Nothing is cleared first: a job that cannot start or
           fails must not leave the site without summaries. -->
      <BModal v-model="showRegenerateModal" title="Regenerate summaries">
        <template #default>
          <p>
            Every cluster gets a new summary, also those that already have one. The published
            summaries stay online until an accepted replacement is ready; the others wait for review
            in the Cache tab.
          </p>
          <p>This may take several minutes and incur API costs.</p>
          <BFormGroup label="Regenerate which clusters?">
            <BFormRadioGroup v-model="regenerateType" :options="regenerateOptions" stacked />
          </BFormGroup>
        </template>
        <template #footer>
          <BButton variant="secondary" @click="showRegenerateModal = false">Cancel</BButton>
          <BButton
            variant="primary"
            data-testid="llm-regenerate-confirm"
            @click="handleForcedRegenerate"
          >
            Regenerate
          </BButton>
        </template>
      </BModal>
    </BContainer>
  </AuthenticatedPageShell>
</template>

<script setup lang="ts">
import AuthenticatedPageShell from '@/components/layout/AuthenticatedPageShell.vue';
import AdminOperationPanel from '@/components/admin/AdminOperationPanel.vue';
import LlmOverviewPanel from './LlmOverviewPanel.vue';
import { ref, onMounted } from 'vue';
import { useLlmAdmin } from '@/composables/useLlmAdmin';
import useToast from '@/composables/useToast';
import { extractApiErrorMessage } from '@/utils/api-errors';
import LlmConfigPanel from '@/components/llm/LlmConfigPanel.vue';
import LlmPromptViewer from '@/components/llm/LlmPromptViewer.vue';
import LlmCacheManager from '@/components/llm/LlmCacheManager.vue';
import LlmLogViewer from '@/components/llm/LlmLogViewer.vue';
import type { ClusterType } from '@/types/llm';
import { useLlmAdminTabs } from './useLlmAdminTabs';
import { useLlmCacheOverview } from './useLlmCacheOverview';
import { useLlmRegenerationJobs } from './useLlmRegenerationJobs';
import { useDelayedFlag } from './adminDisplay';
import { useHead } from '@unhead/vue';

useHead({ title: 'LLM Administration' });

const { makeToast } = useToast();
const {
  config,
  prompts,
  cacheStats,
  loading,
  fetchConfig,
  fetchPrompts,
  fetchCacheStats,
  updateModel,
  resetModel,
  clearCache,
  triggerRegeneration,
  updateValidationStatus,
} = useLlmAdmin();

// Spinners only after 300 ms, so a fast load never flashes one.
const showLoading = useDelayedFlag(loading);

// Local state
const showRegenerateModal = ref(false);
const regenerateType = ref<ClusterType | 'all'>('all');
const regenerationFeedback = ref('');
const regenerationFeedbackVariant = ref<'success' | 'danger' | 'info' | 'warning'>('info');

const { tabs, activeTab, setActiveTab } = useLlmAdminTabs();

const { overviewDescription, cacheHealthLabel, cacheSummaryRows } = useLlmCacheOverview(
  config,
  cacheStats
);

const {
  regenerationFeedbackIcon,
  isAnyRegenerationLoading,
  visibleRegenerationJobs,
  functionalRegenerationJob,
  phenotypeRegenerationJob,
  rehydrateRegenerationJobs,
  startRegenerationTrackers,
} = useLlmRegenerationJobs(
  { makeToast, fetchCacheStats },
  { regenerationFeedback, regenerationFeedbackVariant }
);

const regenerateOptions = [
  { text: 'All clusters', value: 'all' },
  { text: 'Functional clusters only', value: 'functional' },
  { text: 'Phenotype clusters only', value: 'phenotype' },
];

// Lifecycle
onMounted(async () => {
  rehydrateRegenerationJobs();
  await refreshAll();
});

// Methods.
// v11.0 closeout F2a: the `useLlmAdmin` composable no longer accepts a
// `token` parameter — the `apiClient` request interceptor reads
// `useAuth().token.value` on every outbound call and injects the Bearer
// header. Call sites therefore just call `fetchConfig()` / `fetchPrompts()`
// / etc. directly. See `.planning/_archive/legacy-plans/v11.0/closeout.md` §3 F2a.
async function refreshAll() {
  try {
    await Promise.all([fetchConfig(), fetchPrompts(), fetchCacheStats()]);
  } catch {
    makeToast('Failed to load LLM configuration', 'Error', 'danger');
  }
}

/** Shows what is stored, also after a refused change. */
async function reloadConfig() {
  try {
    await fetchConfig();
  } catch {
    makeToast('The configuration could not be reloaded', 'Warning', 'warning');
  }
}

async function handleModelUpdate(model: string) {
  try {
    await updateModel(model);
    makeToast(`Model updated to ${model}`, 'Success', 'success');
  } catch (err) {
    makeToast(extractApiErrorMessage(err, 'Failed to update model'), 'Error', 'danger');
  }
  await reloadConfig();
}

async function handleModelReset() {
  try {
    const result = await resetModel();
    makeToast(result.message, 'Success', 'success');
  } catch (err) {
    makeToast(extractApiErrorMessage(err, 'Failed to reset model'), 'Error', 'danger');
  }
  await reloadConfig();
}

async function handleCacheClear(type: ClusterType | 'all') {
  try {
    const result = await clearCache(type);
    makeToast(`Cleared ${result.cleared_count} cached summaries`, 'Success', 'success');
    await fetchCacheStats();
  } catch {
    makeToast('Failed to clear cache', 'Error', 'danger');
  }
}

async function handleRegenerate(type: ClusterType | 'all', force = false) {
  try {
    regenerationFeedback.value = '';
    const result = await triggerRegeneration(type, force);
    startRegenerationTrackers(result, type);
    if (result.status !== 'skipped') {
      makeToast('Regeneration job submitted', 'Info', 'info');
    }
  } catch (err) {
    regenerationFeedback.value = extractApiErrorMessage(
      err,
      'Failed to start regeneration. Check your configuration and API logs.'
    );
    regenerationFeedbackVariant.value = 'danger';
    makeToast('Failed to start regeneration', 'Error', 'danger');
  }
}

async function handleForcedRegenerate() {
  showRegenerateModal.value = false;
  await handleRegenerate(regenerateType.value, true);
}

async function handleValidate(cacheId: number, action: 'validate' | 'reject') {
  try {
    await updateValidationStatus(cacheId, action);
    makeToast(`Summary ${action === 'validate' ? 'approved' : 'rejected'}`, 'Success', 'success');
  } catch (err) {
    makeToast(extractApiErrorMessage(err, `Failed to ${action} summary`), 'Error', 'danger');
  }
  // Also after a refusal: somebody else may have replaced or decided the entry.
  await fetchCacheStats().catch(() => undefined);
}
</script>

<style scoped>
@media (max-width: 575.98px) {
  .admin-tabs {
    gap: 0.25rem;
  }
}
</style>
