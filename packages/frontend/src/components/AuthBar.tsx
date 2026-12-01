import { useTranslation } from 'react-i18next';

import { logoutNoticeKey } from '../odin/authStatus';
import { useOdinConnect } from '../odin/useOdinConnect';

/** Shorten a principal for display: `abcde-…-xyz12`. */
function shortPrincipal(principal: string): string {
    if (principal.length <= 16) {
        return principal;
    }
    return `${principal.slice(0, 6)}…${principal.slice(-5)}`;
}

const styles: Record<string, React.CSSProperties> = {
    bar: {
        display: 'flex',
        flexWrap: 'wrap',
        alignItems: 'center',
        gap: '0.75rem',
        minHeight: '40px',
    },
    button: {
        padding: '0.5rem 1rem',
        borderRadius: '8px',
        border: 'none',
        background: '#f7931a',
        color: '#fff',
        fontWeight: 600,
        cursor: 'pointer',
        flexShrink: 0,
    },
    secondary: {
        padding: '0.4rem 0.8rem',
        borderRadius: '8px',
        border: '1px solid #ccc',
        background: 'transparent',
        color: 'inherit',
        cursor: 'pointer',
        flexShrink: 0,
        whiteSpace: 'nowrap',
    },
    avatar: {
        width: '32px',
        height: '32px',
        borderRadius: '50%',
        objectFit: 'cover',
        background: '#eee',
        flexShrink: 0,
    },
    // Avatar plus the stacked username/principal, kept together as one chip.
    identity: {
        display: 'flex',
        alignItems: 'center',
        gap: '0.5rem',
        minWidth: 0,
    },
    identityText: {
        display: 'flex',
        flexDirection: 'column',
        lineHeight: 1.25,
        minWidth: 0,
    },
    // Usernames are user-supplied and can be long, so this one item is allowed
    // to shrink — but it truncates with an ellipsis rather than wrapping.
    name: {
        fontWeight: 600,
        whiteSpace: 'nowrap',
        overflow: 'hidden',
        textOverflow: 'ellipsis',
        minWidth: 0,
        maxWidth: '16ch',
    },
    principal: {
        fontFamily: 'ui-monospace, monospace',
        fontSize: '0.85rem',
        opacity: 0.7,
        whiteSpace: 'nowrap',
        flexShrink: 0,
    },
    error: { color: '#c0392b', fontSize: '0.9rem' },
    notice: { fontSize: '0.9rem', opacity: 0.8 },
};

/**
 * Connect/account control. Renders the right affordance for each auth state:
 * a loading hint while restoring, a Connect button when disconnected (or after
 * an error, with the error shown), and the connected identity + Disconnect once
 * authenticated. When the SDK logged the user out on its own (a logout on
 * odin.fun, or an expired session), the Connect button comes with a notice
 * saying why.
 */
export function AuthBar() {
    const { t } = useTranslation();
    const {
        status,
        principal,
        profile,
        user,
        error,
        logoutReason,
        connect,
        disconnect,
    } = useOdinConnect();

    if (status === 'restoring') {
        return <div style={styles.bar}>{t('auth.restoring')}</div>;
    }

    if (status === 'connected' && principal !== null && user !== null) {
        return (
            <div style={styles.bar}>
                <div style={styles.identity}>
                    {profile?.image ? (
                        <img
                            // Env-aware (dev/local/prod image hosts differ).
                            src={user.buildAvatarImageUrl()}
                            alt={profile.username}
                            style={styles.avatar}
                        />
                    ) : (
                        <div style={styles.avatar} aria-hidden="true" />
                    )}
                    <div style={styles.identityText}>
                        <span style={styles.name}>
                            {profile?.username ?? t('auth.connected')}
                        </span>
                        <span style={styles.principal} title={principal}>
                            {shortPrincipal(principal)}
                        </span>
                    </div>
                </div>
                <button
                    type="button"
                    style={styles.secondary}
                    onClick={disconnect}
                >
                    {t('auth.disconnect')}
                </button>
            </div>
        );
    }

    const connecting = status === 'connecting';
    const noticeKey =
        status === 'disconnected' ? logoutNoticeKey(logoutReason) : null;
    return (
        <div style={styles.bar}>
            <button
                type="button"
                style={styles.button}
                onClick={connect}
                disabled={connecting}
            >
                {connecting ? t('auth.connecting') : t('auth.connect')}
            </button>
            {status === 'error' && error !== null ? (
                <span style={styles.error} role="alert">
                    {error}
                </span>
            ) : null}
            {noticeKey !== null ? (
                <span style={styles.notice} role="status">
                    {t(noticeKey)}
                </span>
            ) : null}
        </div>
    );
}
