// app/src/views/admin/composables/useUserMutations.ts
import { computed, ref } from 'vue';
import { changePassword as apiChangePassword } from '@/api/auth';
import { deleteUser as apiDeleteUser, updateUser as apiUpdateUser } from '@/api/user';
import type { UpdateUserRequest } from '@/api/user';
import { extractApiErrorMessage } from '@/utils/api-errors';
import { approvalMailWarning, mailFailed } from '@/utils/mailNotice';

export interface UseUserMutationsOptions {
  onToast?: (...args: unknown[]) => void;
  onSuccess?: () => void;
}

export interface ChangePasswordArgs {
  userId: number;
  newPassword: string;
  confirmPassword: string;
}

export interface UpdateUserPayload {
  user_id: number;
  user_name: string;
  email: string;
  abbreviation: string;
  first_name: string;
  family_name: string;
  user_role: string;
  approved: boolean | number;
  orcid?: string | null;
  comment?: string;
}

/** Uniform index below `length` (at most 256) from the browser's secure generator. */
function randomIndex(length: number): number {
  // Bytes above the largest multiple of `length` would favour the first indexes.
  const limit = 256 - (256 % length);
  const byte = new Uint8Array(1);
  do {
    crypto.getRandomValues(byte);
  } while (byte[0] >= limit);
  return byte[0] % length;
}

const emptyPasswordChange = () => ({ newPassword: '', confirmPassword: '', showPassword: false });

export function useUserMutations(options: UseUserMutationsOptions = {}) {
  const { onToast, onSuccess } = options;
  const isUpdating = ref(false);
  const isDeleting = ref(false);
  const isChangingPassword = ref(false);

  const passwordChange = ref(emptyPasswordChange());

  /** A typed or generated password belongs to one user and one opened dialog. */
  function clearPasswordChange(): void {
    passwordChange.value = emptyPasswordChange();
  }

  const passwordValidation = computed(() => {
    const pw = passwordChange.value.newPassword;
    const rules = {
      minLength: { label: 'At least 8 characters', valid: pw.length >= 8 },
      hasUppercase: { label: 'At least one uppercase letter', valid: /[A-Z]/.test(pw) },
      hasLowercase: { label: 'At least one lowercase letter', valid: /[a-z]/.test(pw) },
      hasNumber: { label: 'At least one number', valid: /[0-9]/.test(pw) },
      hasSpecial: {
        label: 'At least one special character (!@#$%^&*)',
        valid: /[!@#$%^&*]/.test(pw),
      },
    };
    const isValid = pw.length > 0 && Object.values(rules).every((r) => r.valid);
    return { rules, isValid: pw.length > 0 ? isValid : null };
  });

  async function deleteUser(user: { user_id: number }): Promise<void> {
    if (isDeleting.value) return;
    isDeleting.value = true;
    try {
      await apiDeleteUser(user.user_id);
      onToast?.('User deleted successfully', 'Success', 'success');
      onSuccess?.();
    } catch (e) {
      onToast?.(extractApiErrorMessage(e, 'Failed to delete the user.'), 'Error', 'danger');
      throw e;
    } finally {
      isDeleting.value = false;
    }
  }

  async function updateUser(payload: UpdateUserPayload): Promise<void> {
    if (isUpdating.value) return;
    isUpdating.value = true;
    const updatePayload: Record<string, unknown> = {
      user_id: payload.user_id,
      user_name: payload.user_name,
      email: payload.email,
      abbreviation: payload.abbreviation,
      first_name: payload.first_name,
      family_name: payload.family_name,
      user_role: payload.user_role,
      approved: payload.approved ? 1 : 0,
    };
    // Send orcid/comment unconditionally so an admin clearing an existing
    // value to empty is persisted (the API maps these to user table columns).
    // A cleared ORCID is null: the column is unique, so a second user with ''
    // could not be saved. A cleared comment is the empty string.
    if (payload.orcid !== undefined) updatePayload.orcid = payload.orcid?.trim() || null;
    if (payload.comment !== undefined) updatePayload.comment = payload.comment ?? '';
    try {
      const result = await apiUpdateUser({
        user_details: updatePayload as UpdateUserRequest['user_details'],
      });
      if (mailFailed(result)) {
        const warning = approvalMailWarning([payload.user_name]);
        onToast?.(warning, 'Approved, but email not sent', 'warning', false);
      } else {
        onToast?.('User updated successfully', 'Success', 'success');
      }
      onSuccess?.();
    } catch (e) {
      onToast?.(extractApiErrorMessage(e, 'Failed to update the user.'), 'Error', 'danger');
      throw e;
    } finally {
      isUpdating.value = false;
    }
  }

  async function changePassword(args: ChangePasswordArgs): Promise<void> {
    if (args.newPassword !== args.confirmPassword) {
      const err = new Error('Passwords do not match');
      onToast?.(err.message, 'Validation Error', 'warning');
      throw err;
    }
    if (isChangingPassword.value) return;
    isChangingPassword.value = true;
    try {
      await apiChangePassword({
        user_id_pass_change: args.userId,
        old_pass: '',
        new_pass_1: args.newPassword,
        new_pass_2: args.confirmPassword,
      });
      onToast?.(`Password changed successfully`, 'Password Changed', 'success', true, 5000);
      clearPasswordChange();
    } catch (e) {
      const errorMsg = extractApiErrorMessage(e, 'Failed to change password');
      onToast?.(errorMsg, 'Password Change Failed', 'danger');
      throw e;
    } finally {
      isChangingPassword.value = false;
    }
  }

  function generatePassword(): string {
    const lower = 'abcdefghijklmnopqrstuvwxyz';
    const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const numbers = '0123456789';
    const special = '!@#$%^&*';
    const required = [
      lower[randomIndex(lower.length)],
      upper[randomIndex(upper.length)],
      numbers[randomIndex(numbers.length)],
      special[randomIndex(special.length)],
    ];
    const all = lower + upper + numbers + special;
    while (required.length < 16) required.push(all[randomIndex(all.length)]);
    for (let i = required.length - 1; i > 0; i--) {
      const j = randomIndex(i + 1);
      [required[i], required[j]] = [required[j], required[i]];
    }
    const pw = required.join('');
    passwordChange.value.newPassword = pw;
    passwordChange.value.confirmPassword = pw;
    passwordChange.value.showPassword = true;
    return pw;
  }

  return {
    isUpdating,
    isDeleting,
    isChangingPassword,
    passwordChange,
    passwordValidation,
    deleteUser,
    updateUser,
    changePassword,
    clearPasswordChange,
    generatePassword,
  };
}
