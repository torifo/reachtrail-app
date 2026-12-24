# macOS 配布手順

ReachTrail の `macOS` 版は、VPS でビルドせず、ローカル Mac 上でビルドと配布物作成を行います。
Apple の開発者アカウントは要りません。

## 署名について

- 署名は ad-hoc（`CODE_SIGN_IDENTITY = "-"`）です。どの Mac でも動きます。
- 開発用の署名（Apple Development）では配りません。無料のチームの許可証は 1 台・7 日しか効かず、
  2026年5月の版は、それで起動した瞬間に止められていました。署名に Apple ID のメールアドレスも入ります。
- 許可証の要る許可（`keychain-access-groups` など）を entitlements に足すと、同じことが起きます。
  Google ログインを `google_sign_in` ではなくブラウザーで行うのは、そのためです
  （`lib/services/browser_google_sign_in.dart` と `macos/Runner/MainFlutterWindow.swift`）。
- 公証は受けていないので、ダウンロードした人は最初の 1 回だけ、配布ページの手順で開きます。
  警告なしで開かせるには、有料の Apple Developer Program の `Developer ID Application` 署名と公証が要ります。
- ad-hoc の署名は版ごとに変わるので、版を入れ替えた最初の起動で、macOS が
  「ほかのアプリのデータへのアクセス」を確認します（前の版の保存場所を開くため）。

## 1. リリースビルド

```bash
flutter build macos --release \
  --dart-define=PLACE_SEARCH_PROVIDER=yahoo \
  --dart-define=YAHOO_PROXY_BASE_URL=https://api.reachtrail.riumu.net/yahoo/localSearch \
  --dart-define=API_BASE_URL=https://api.reachtrail.riumu.net
```

## 2. 配布用 zip を作成

```bash
./deploy/reachtrail/package-macos.sh
```

生成物:

- `build/macos-dist/reachtrail-macos.zip`
- `build/macos-dist/index.html`（元は `deploy/reachtrail/download-index.html`。版の番号と日付を直しておく）

## 3. 配る前の確認

zip を別のフォルダーに開いて、次を確かめます。

```bash
codesign -dv ReachTrail.app                  # Signature=adhoc、TeamIdentifier=not set
codesign -d --entitlements - ReachTrail.app  # keychain-access-groups と get-task-allow が無い
open ReachTrail.app                          # 起動して、サインインの画面が出る
```

## 4. VPS の download 配下へ同期

```bash
./deploy/reachtrail/sync-download-to-vps.sh
```

同期先:

- `download.reachtrail.riumu.net`
- VPS 上の配置先は `/home/ubuntu/app/reachtrail/download/`

## 5. 公開確認

- `https://download.reachtrail.riumu.net/reachtrail-macos.zip`
- アプリ起動後に Google ログインできること
- Yahoo 検索と `api.reachtrail.riumu.net/auth/google` が通ること

## 補足

- `Developer ID Application` 署名を使うようになったら、`xcrun notarytool store-credentials` で認証情報を
  Keychain に保存し、`./deploy/reachtrail/notarize-macos.sh` で公証を受けます。
- `.dmg` 化は将来対応でよく、MVP では `zip` 配布で十分
- VPS では `macOS` ビルドを行わない
