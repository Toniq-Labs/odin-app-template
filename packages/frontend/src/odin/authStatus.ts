import type { OdinLogoutReason, OdinRequestState } from 'odin-connect';

import type { OdinAuthStatus } from './context';

/** The parts of the SDK state the auth status is derived from. */
interface AuthStateInput {
    status: 'initializing' | 'ready';
    /** Only whether a user is connected matters here. */
    user: unknown;
    request: Pick<OdinRequestState, 'action' | 'status'> | null;
    /** Set when the SDK logged the user out on its own. */
    logoutReason?: OdinLogoutReason;
}

/**
 * Map the SDK's `{ status, user, request, logoutReason? }` onto the
 * template's auth states. Pure, so it is unit-tested without the SDK or a
 * browser.
 *
 * A connected user wins over the latest connect's outcome: a rejected or
 * unverified *re*-connect keeps the previously stored session.
 *
 * An SDK logout wins over a failed connect: the SDK keeps `request` when it
 * logs the user out, so a re-connect that failed while the user was still
 * connected would otherwise come back as an `'error'` and hide the logout
 * notice. The trade-off: a connect that fails *after* such a logout also
 * shows the logout notice (not the connect error) until a connect succeeds,
 * because the SDK keeps `logoutReason` until then.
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
        if (state.logoutReason !== undefined) {
            return 'disconnected';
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
 *   expired  — the API key reached its expiry time while the page was open
 * It is absent after the app's own `disconnect()` and cleared on the next
 * successful connect, so no notice is shown then. It is also absent when a
 * page load finds an expired stored session, and it is not persisted, so a
 * reload shows no notice. Only the SDK instance that logged the user out sets
 * it, so other open tabs most likely show no notice either.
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
