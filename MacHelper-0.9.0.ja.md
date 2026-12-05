MacHelper はディスク解析、重複ファイル検索、リアルタイム指標、履歴クエリ、CLI コマンドの実行速度を高め、メインウィンドウ・メニューバーパネル・すべての機能ページのアニメーションを共有の **Motion** トークンに統一しました。さらにクリーンアップルールを拡充して実行中アプリの所有フォルダ保護を追加し、Homebrew 管理アプリの削除を `brew` 経由に改め、主要な状態機械をシード固定のプロパティテストで検証しています。

### パフォーマンス
- **ディスク解析（`DiskScanner`、`ScanCache`）**：`getattrlistbulk` 列挙から `ATTR_CMNEXT_PRIVATESIZE` を外し、`cloneRefCount > 1` の共有ファイルのみ `getattrlistat` でクローンサイズを取得するように変更しました。保存済みスキャンはネスト JSON からフラットな先行順配列の `ScanCache` v2 へ移行しています。
- **重複ファイル検索（`DuplicateFinder`）**：サイズバケット → inode 統合 → 先頭 4 KB → 先頭/末尾 64 KB → 完全な SHA-256 の段階的フィルタへ刷新し、スレッドごとの再利用バッファとクラウドファイル除外を備えた並列 `open`/`pread` 読み込みを行います。
- **システム指標（`Metrics`）**：PID とカーネル起動時刻をキーとする `ProcessIdentity` キャッシュ（`exec()` 対策の 10 秒有効期限付き）を導入し、CPU／ディスクサンプラーを軽量な `RUSAGE_INFO_V1`/`RUSAGE_INFO_V2` に切り替え、サンプラーテーブルや sysctl バッファ・アプリ表示名・HID/GPU 名・IOReport チャネル情報を再利用／メモ化しました。
- **履歴データベース（`MetricsHistory`）**：`series_sample` に `(series, time)` インデックス（migration v9）を追加し、`processUsage` の分単位集計を SQL 側へ移し、複数行バッチ挿入と単一トランザクションの `settings()` 読み取りを導入しました。
- **クリーンアップスキャンと起動（`CleanScanner`、`ProjectArtifacts`、`AppDelegate`）**：`ClaimedPaths` インデックスで重複判定を高速化し、リポジトリごとに `git ls-files` を 1 回だけバッチ実行します。`machelper status`／`report` ではレート計測の待機中に SMC キー探索とパージ可能容量取得を並列化し、非セッション起動フラグでは `UpdaterController` と `FinderMenuChannel` を起動しないようにしました。

### クリーンアップとアンインストール
- **Homebrew Cask のアンインストール**：**アンインストール** 画面と `machelper uninstall` が `Caskroom` 配下のアプリを検出し、`brew uninstall --cask`（`--zap` は付けない）で本体と登録情報を削除します。選択した関連ファイルは引き続き MacHelper がゴミ箱へ移動し、`--no-homebrew` で従来方式へ切り替えられます。
- **ルールの拡充とディープクリーン**：Apple システムサービス、主要ブラウザ（Zen、Vivaldi、Opera、Opera GX、Chromium、DuckDuckGo、Yandex、Firefox Developer Edition / Nightly）、Office・コミュニケーションアプリ・開発ツール（Antigravity、Cursor、Windsurf、Docker Desktop、JetBrains 各 IDE の EAP／RustRover／Toolbox、rustup）向けのルール、npm ルールの拡張（`_prebuilds` を追加）と、ローテート済み診断記録・アーカイブ済み電源ログ用のディープクリーン対象を追加しました。
- **DB・オフラインデータ・実行中アプリ保護**：使用中のシステム SQLite データベース（`-wal`/`-shm` 含む）と `.timesync` を保護し、Spotify のオフライン再生データ（`Data`／`Storage`）を `app.spotify-caches` と `user.caches` の両方から除外しました。ワイルドカードルール（`app-support.caches`、`user.caches`、`user.logs`）は汎用サフィックスを除外しつつ実行中アプリのフォルダをスキャン時・削除時ともにスキップします。

### インターフェースとアニメーション
- ページ切り替え時の空白フレームを解消し、`Motion.pageIn` を不透明のまま挿入してコンテナをクリップし、「視差効果を減らす」有効時はページ遷移アニメーションや `FinderHUD` のフェードを適切に省略して `orderOut` します。
- すべての機能ページと `HelperRecoveryBanner` を共通 `Motion` トークンへ統一し、トランジションを永続コンテナ内の条件ビューへ移動して二重アニメーションを解消し、`TreemapChart` のアクセシビリティラベルと `DiskChartLayoutTicket` による古いレイアウト破棄を追加しました。

### ケーブルと CLI
- **ケーブル** 画面で USB デバイスツリーを物理ポートごとに分割し、全幅カードレイアウトや必要な場合のみの e-marker 未搭載警告へ刷新しました。
- `machelper updates` は既定でバックグラウンドの `brew update` を実行せずローカルカタログを即座に読み取り、テキスト出力に `--refresh` の案内を表示します。`machelper report` も不要な更新待機を行いません。

### 信頼性とテスト
- モニタ、アラート、ケーブル、ヘルス、設定移行、クリーン、ファン制御、特権操作、権限、Tweaks、Helper XPC 接続について値型の状態機械とシード付きプロパティテストを導入し、`SecurityAudit.tool()` のタイムアウト、`FinderMenuRequest` のパス正規化、`QuitGuard` のイベント複製失敗時のフォールバックを修正しました。
