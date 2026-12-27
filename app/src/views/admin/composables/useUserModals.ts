// app/src/views/admin/composables/useUserModals.ts
import { ref } from 'vue';

export interface UserSummary {
  user_id: number;
  user_name: string;
  user_role: string;
  email?: string;
  approved?: number | boolean;
  abbreviation?: string;
  first_name?: string;
  family_name?: string;
  orcid?: string;
  comment?: string;
}

export interface UseUserModalsOptions {
  onToast?: (...args: unknown[]) => void;
}

export function useUserModals(options: UseUserModalsOptions = {}) {
  const { onToast } = options;

  const isDeleteOpen = ref(false);
  const isUpdateOpen = ref(false);
  const isBulkApproveOpen = ref(false);
  const isBulkDeleteOpen = ref(false);
  const isBulkRoleOpen = ref(false);

  const userToDelete = ref<Partial<UserSummary>>({});
  const userToUpdate = ref<Partial<UserSummary>>({});
  const bulkApproveUsernames = ref<string[]>([]);
  const bulkDeleteUsernames = ref<string[]>([]);
  const bulkRoleUsernames = ref<string[]>([]);
  /** The users a bulk dialog was opened for; the confirm acts on exactly these. */
  const bulkUserIds = ref<number[]>([]);
  const deleteConfirmText = ref('');
  const bulkRoleSelection = ref('');

  function promptDelete(user: UserSummary): void {
    userToDelete.value = user;
    isDeleteOpen.value = true;
  }

  function editUser(user: UserSummary): void {
    userToUpdate.value = { ...user };
    isUpdateOpen.value = true;
  }

  function ensureNonEmpty(userIds: number[], action: string): void {
    if (userIds.length === 0) {
      const err = new Error('No users selected');
      onToast?.(err.message, action, 'warning');
      throw err;
    }
  }

  /** Every selected user gets a line, also one that is not in `allUsers`. */
  function namesOf(userIds: number[], allUsers: UserSummary[]): string[] {
    const names = new Map(allUsers.map((u) => [u.user_id, u.user_name]));
    return userIds.map((id) => names.get(id) ?? `User #${id}`);
  }

  function openBulkApprove(userIds: number[], allUsers: UserSummary[]): void {
    ensureNonEmpty(userIds, 'Bulk Approve');
    bulkUserIds.value = [...userIds];
    bulkApproveUsernames.value = namesOf(userIds, allUsers);
    isBulkApproveOpen.value = true;
  }

  function openBulkDelete(userIds: number[], allUsers: UserSummary[]): void {
    ensureNonEmpty(userIds, 'Bulk Delete');
    const admins = allUsers.filter(
      (u) => userIds.includes(u.user_id) && u.user_role === 'Administrator'
    );
    if (admins.length > 0) {
      const err = new Error(`Cannot delete: selection contains ${admins.length} admin user(s)`);
      onToast?.(err.message, 'Delete Blocked', 'danger');
      throw err;
    }
    bulkUserIds.value = [...userIds];
    bulkDeleteUsernames.value = namesOf(userIds, allUsers);
    deleteConfirmText.value = '';
    isBulkDeleteOpen.value = true;
  }

  function openBulkRole(userIds: number[], allUsers: UserSummary[]): void {
    ensureNonEmpty(userIds, 'Assign Role');
    bulkUserIds.value = [...userIds];
    bulkRoleUsernames.value = namesOf(userIds, allUsers);
    bulkRoleSelection.value = '';
    isBulkRoleOpen.value = true;
  }

  function close(): void {
    isDeleteOpen.value = false;
    isUpdateOpen.value = false;
    isBulkApproveOpen.value = false;
    isBulkDeleteOpen.value = false;
    isBulkRoleOpen.value = false;
    userToDelete.value = {};
    userToUpdate.value = {};
    bulkUserIds.value = [];
    bulkApproveUsernames.value = [];
    bulkDeleteUsernames.value = [];
    bulkRoleUsernames.value = [];
    deleteConfirmText.value = '';
    bulkRoleSelection.value = '';
  }

  return {
    isDeleteOpen,
    isUpdateOpen,
    isBulkApproveOpen,
    isBulkDeleteOpen,
    isBulkRoleOpen,
    userToDelete,
    userToUpdate,
    bulkApproveUsernames,
    bulkDeleteUsernames,
    bulkRoleUsernames,
    bulkUserIds,
    deleteConfirmText,
    bulkRoleSelection,
    promptDelete,
    editUser,
    openBulkApprove,
    openBulkDelete,
    openBulkRole,
    close,
  };
}
