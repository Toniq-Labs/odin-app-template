import type { OdinLogoutReason, OdinRequestState } from 'odin-connect';

import type { OdinAuthStatus } from './context';

/** The parts of the SDK state the auth status is derived from. */
interface AuthStateInput {
    status: 'initializing' | 'ready';
    /** Only whether a user is connected matters here. */
    user: unknown;
    request: Pick<OdinRequestState, 'action' | 'status'> | null;
}

/**
 * Map the SDK's `{ status, user, request }` onto the template's auth states.
 * Pure, so it is unit-tested without the SDK or a browser.
 *
 * A connected user wins over the latest connect's outcome: a rejected or
 * unverified *re*-connect keeps the previously stored session.
 */
export function deriveAuthStatus(state: AuthStateInput): OdinAuthStatus {
    if (state.status === 'initializing') {
        return 'restoring';
    }
    if (state.user !== null) {
        return 'connected';
    }
    const { request } = state;
    if (request?.action === 'connect') {
        if (request.status === 'pending') {
            return 'connecting';
        }
        if (
            request.status === 'rejected' ||
            request.status === 'failed' ||
            request.status === 'unverified'
        ) {
            return 'error';
        }
    }
    return 'disconnected';
}

/**
 * i18n key of the notice for a logout the SDK made on its own, else null.
 * odin-connect 2.1 sets `state.logoutReason` when it logs the user out:
 *   revoked  — the user logged out on odin.fun (the session check got a 401,
 *              or an action came back `session_revoked`)
 *   expired  — the API key reached its expiry time
 * It is absent after the app's own `disconnect()` and cleared on the next
 * successful connect, so no notice is shown then.
 */
export function logoutNoticeKey(
    reason: OdinLogoutReason | null | undefined,
): 'auth.signedOutOnOdin' | 'auth.sessionExpired' | null {
    switch (reason) {
        case 'revoked':
            return 'auth.signedOutOnOdin';
        case 'expired':
            return 'auth.sessionExpired';
        default:
            return null;
    }
}
