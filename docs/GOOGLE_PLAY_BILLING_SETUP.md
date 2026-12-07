# HeartTalk — Google Play Billing setup

## Selected billing route

The Android app uses Google Play Billing for digital coin packs. The hosted website keeps its existing Cashfree checkout; the Android WebView bridge selects Play Billing when it is running inside the native HeartTalk app.

Do not enable Cashfree checkout inside the Play Store app unless HeartTalk is formally enrolled in an eligible Google Play alternative-billing program and has completed all programme requirements.

## One-time products

Create these as **one-time consumable products** in Play Console. Product IDs are case-sensitive and must match the database catalogue.

| Package | Play product ID | Price | Coins |
|---|---|---:|---:|
| Trial Pack | `hearttalk_coins_trial` | ₹20 | 25 |
| Mini Pack | `hearttalk_coins_mini` | ₹40 | 50 |
| Basic Pack | `hearttalk_coins_basic` | ₹100 | 120 |
| Value Pack | `hearttalk_coins_value` | ₹150 | 170 |
| Plus Pack | `hearttalk_coins_plus` | ₹200 | 225 |
| Pro Pack | `hearttalk_coins_pro` | ₹500 | 530 |
| Ultra Pack | `hearttalk_coins_ultra` | ₹1,000 | 1,050 |

The database maps the product IDs to the existing active server-side package catalogue. Do not change the prices in Play Console without updating and verifying that catalogue.

## Google Play Developer API credential

1. In Google Cloud, enable the Google Play Android Developer API for the project associated with the app.
2. Create a dedicated service account for server-side purchase verification.
3. Grant that service account the minimum required Play Console permissions to view order and purchase information for the HeartTalk app.
4. Store the complete service-account JSON as the Supabase Edge Function secret named `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`.
5. Set `GOOGLE_PLAY_PACKAGE_NAME` to `com.hearttalk.app`.

Never put the service-account JSON in GitHub, website JavaScript, or the Android APK. The verifier fails closed when the credential is missing.

## Test before production

1. Add owner-controlled Google Play license testers in Play Console.
2. Publish the app to an Internal testing track and add the tester accounts.
3. Install the app from its Google Play testing link. A sideloaded debug APK is not a substitute for testing the Play Store purchase flow.
4. Confirm each product loads with the expected rupee price.
5. Complete test purchases for all seven products.
6. Confirm the server verifies the product, INR listing price, order state, purchase token, and obfuscated HeartTalk account ID.
7. Confirm the correct paid and bonus coins appear exactly once in the wallet.
8. Test a pending purchase, cancellation, retry after app restart, and duplicate receipt delivery.
9. Confirm a Host account cannot buy coins and a failed verification never credits coins.

## Upload signing certificate

The public upload certificate is `HeartTalk-upload-certificate.pem`. Register it in Play Console when configuring the app's upload key. Keep the private upload keystore and passwords offline and private. Never commit them to this repository.

## Release blockers

- The service-account secret has not yet been configured in Supabase.
- The seven one-time Play products have not yet been created and activated in Play Console.
- A real Google Play internal-track purchase has not yet been completed.
- The branch must be reviewed and merged to `main` before its hosted website checkout routing becomes production-visible.
- User, Host, and Admin real-device tests are still required.
- Legal operator identity and the production account-deletion/anonymisation process still need completion and review.
