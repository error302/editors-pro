# Editors Pro monetization

The free edition includes ordinary video editing, basic PhotoLab, standard effects, basic local processing, and 1080p export without a watermark. Premium can add licensed resources and advanced features after the purchaser can preview what they will get.

## Play product catalogue

| Product ID | Play product type | Offer |
| --- | --- | --- |
| `editors_pro_premium` | Subscription | Monthly and annual base plans |
| `editors_pro_lifetime` | Non-consumable | Lifetime access to the included offline features |
| `cinema_collection_01` | Non-consumable | Cinema Collection 01 |
| `analog_film_pack` | Non-consumable | Analog Film Pack |
| `motion_fx_pack` | Non-consumable | Motion FX Pack |

Load local prices, billing period, and offer terms from Play before displaying a purchase action. Compute annual savings only from comparable, simultaneously available localized offers. The premium screen should offer Restore Purchases, Manage Subscription, terms, privacy, and Continue with Free.

## Purchase and entitlement architecture

Use Flutter `in_app_purchase` with a Play Billing version accepted on the release date. A transaction reaches the server through an authenticated request. Verify the package, account binding, purchase token, product and current purchase state through the Google Play Developer API. Deduplicate token processing and acknowledge verified purchases before the acknowledgement deadline. Pending transactions confer no entitlement. Restore reconciles current Play purchases with the server. Real-time developer notifications trigger a fresh Google Play lookup for subscription and one-time purchase changes.

The server signs account-bound feature grants with a bounded offline verification period. Subscriptions and gifts expire independently. Revocations and refunds take effect on reconciliation or by the end of the offline window. The client combines valid grants and preserves project and edit data on expiry. Lifetime purchases survive reinstall through restore. Signing keys and Play service credentials stay server-side.

The private owner portal described in the attached administration brief also requires an authoritative account service. Keep founder, administrator and staff permissions separate from editing entitlements. Bootstrap the founder on the server, require MFA for privileged actions, and audit complimentary grants, redemptions and revocations. A gift creates a signed grant with a scope and expiry and creates no Play order. The portal receives business and entitlement metadata only.

## Resource store, ads and AI credits

Each pack needs a versioned manifest with an immutable asset hash and verified redistribution rights. Allow previews and show owned packs. Use real preview renders and publish each resource only after testing preview and export.

Rewarded ads are optional and separate from editing. Show the exact reward and expiry before consent. Verify completion, cap frequency, and keep ads away from playback, editing, mixing, and rendering. Keep Premium ad-free. Use AdMob test advertisements during development and validate consent and reporting before enabling production ads.

Future AI Cloud can use the connected-provider interface after metering, verified credit balances, cancellation, and refund handling are in place. The local features and BYOK use their existing funding model. Provider-supported analytics should report aggregate product events only, with no private media or project contents.

## Play release status

Products, ads, server verification, Premium grants, the Creative Store, and the private admin portal are pending. This checkout has no authorized upload signing credentials or verified purchase backend. Preserve `com.editorspro.editors_pro` and the existing signing identity. Use Play internal testing and licensing testers for paid, pending, cancelled, restored, expired, refunded and revoked purchases before enabling checkout.

- [Play Billing Library support dates](https://developer.android.com/google/play/billing/deprecation-faq)
- [Secure Play Billing integration](https://developer.android.com/google/play/billing/security)
- [AdMob Flutter rewarded ads](https://developers.google.com/admob/flutter/rewarded)
- [Editors Pro release checklist](RELEASE_CHECKLIST.md)
