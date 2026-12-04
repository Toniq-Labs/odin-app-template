import { describe, expect, it } from 'vitest';

import { deriveAuthStatus, logoutNoticeKey } from './authStatus';

const connectRequest = (status: 'pending' | 'success' | 'rejected' | 'failed' | 'unverified') =>
    ({ action: 'connect', status }) as const;

describe('deriveAuthStatus', () => {
    it('is restoring while the SDK initializes', () => {
        expect(deriveAuthStatus({ status: 'initializing', user: null, request: null })).toBe('restoring');
    });

    it('is disconnected when ready without a user or request', () => {
        expect(deriveAuthStatus({ status: 'ready', user: null, request: null })).toBe('disconnected');
    });

    it('is connecting while a connect is pending', () => {
        expect(deriveAuthStatus({ status: 'ready', user: null, request: connectRequest('pending') })).toBe('connecting');
    });

    it.each(['rejected', 'failed', 'unverified'] as const)('is error after a %s connect', (status) => {
        expect(deriveAuthStatus({ status: 'ready', user: null, request: connectRequest(status) })).toBe('error');
    });

    it('stays connected when a re-connect is rejected (the stored session is kept)', () => {
        expect(deriveAuthStatus({ status: 'ready', user: {}, request: connectRequest('rejected') })).toBe('connected');
    });

    it('ignores action requests when deciding the auth status', () => {
        const approve = { action: 'icrc_approve', status: 'rejected' } as const;
        expect(deriveAuthStatus({ status: 'ready', user: null, request: approve })).toBe('disconnected');
        expect(deriveAuthStatus({ status: 'ready', user: {}, request: approve })).toBe('connected');
    });
});

describe('logoutNoticeKey', () => {
    it('explains a logout on odin.fun', () => {
        expect(logoutNoticeKey('revoked')).toBe('auth.signedOutOnOdin');
    });

    it('explains an expired session', () => {
        expect(logoutNoticeKey('expired')).toBe('auth.sessionExpired');
    });

    it('shows nothing without a reason (the app disconnected itself)', () => {
        expect(logoutNoticeKey(undefined)).toBeNull();
        expect(logoutNoticeKey(null)).toBeNull();
    });
});

describe('deriveAuthStatus after an SDK logout', () => {
    it('is disconnected once the SDK clears the user, whatever the last action', () => {
        const revoked = { action: 'icrc_approve', status: 'rejected' } as const;
        expect(deriveAuthStatus({ status: 'ready', user: null, request: revoked, logoutReason: 'revoked' })).toBe('disconnected');
        expect(deriveAuthStatus({ status: 'ready', user: null, request: null, logoutReason: 'expired' })).toBe('disconnected');
    });

    // A re-connect that failed while the user was still connected keeps its
    // request through the logout; the logout notice must not be hidden by it.
    it.each(['rejected', 'failed', 'unverified'] as const)(
        'is disconnected, not error, when the kept connect request is %s',
        (status) => {
            expect(
                deriveAuthStatus({ status: 'ready', user: null, request: connectRequest(status), logoutReason: 'revoked' }),
            ).toBe('disconnected');
        },
    );

    it('is connecting while a new connect after the logout is pending', () => {
        expect(
            deriveAuthStatus({ status: 'ready', user: null, request: connectRequest('pending'), logoutReason: 'revoked' }),
        ).toBe('connecting');
    });
});
