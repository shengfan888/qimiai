# Native application login

The ordinary Mac login uses the existing OIDC provider and internal identity/MFA
policy. It does not require a pre-existing device token and does not unlock the
administrator area.

1. The app retains a random state (32–128 characters) and an RFC 7636 verifier
   (43–128 unreserved ASCII characters). It opens the system browser at
   `GET /v1/auth/native/start?state=...&challenge=...&device_name=...`, where
   `challenge` is the unpadded base64url SHA-256 of the verifier (43 characters)
   and `device_name` is 1–100 characters.
2. The server starts its ordinary internal OIDC flow with a separate provider
   state/nonce/PKCE pair and an HttpOnly `fde_oidc` browser cookie. Arbitrary
   redirect targets and additional query fields are rejected.
3. After verified internal login, the server redirects only to
   `fde-workbench://auth/callback?code=...&state=...`. The app must verify the
   returned state against its pending attempt before continuing. The code is
   opaque, expires after 120 seconds, and is stored only as a hash. Neither a
   device token nor an administrator session is placed in the callback URL.
4. The app sends `POST /v1/auth/native/exchange` with JSON `{code, verifier}`.
   Success returns `{account_id, device_id, token, expires_at}`. Store the token
   using the app's private credential store. It is an ordinary 30-day device
   credential subject to the existing project ACL and device revocation rules.

The exchange is public because the one-time code and PKCE verifier are its proof.
It uses a database row lock, rechecks current active/internal identity, and creates
at most one device per grant. An incorrect verifier leaves a valid grant usable.
Expired, consumed, or mismatching grants return `401 native_login_invalid`;
identity revocation or a change to customer identity returns
`403 internal_identity_required`. No idempotency cache stores or replays the
returned token. If a successful exchange response is lost, start a fresh login.

Existing web login and the device-to-browser handoff continue to work separately.
Administrator access still requires a current internal browser session plus the
existing explicit administrator reauthentication. Native login grants are pruned
with the other expired protocol state; principal and device history are retained.
