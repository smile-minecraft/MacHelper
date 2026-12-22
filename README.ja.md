<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="呼吸したり、手を振ったり、跳ねたり、お祝いしたりする MacHelper のドット絵スライムマスコット">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>macOS 14 以降向けネイティブ Swift 製メニューバーシステムモニタ、ファン制御、クリーナー、ディスク分析 & AI 対応 CLI（Apple Silicon 主対応、Intel は実験的）。</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="Apple Silicon 主対応、Intel は実験的（実機未検証）">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="Webサイトとドキュメント"></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <b>日本語</b> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <a href="#machelper-が選ばれる理由">選ばれる理由</a> ·
  <a href="#インストール">インストール</a> ·
  <a href="#アンインストール">アンインストール</a> ·
  <a href="#機能">機能</a> ·
  <a href="#プライバシー">プライバシー</a> ·
  <a href="#初回起動">初回起動</a> ·
  <a href="#コマンドライン">CLI</a> ·
  <a href="#ai-エージェントで使う">AI エージェント</a> ·
  <a href="#互換性">互換性</a> ·
  <a href="#よくある質問">FAQ</a> ·
  <a href="#ソースからのビルド">ビルド</a>
</p>

---

MacHelper は、macOS 14 以降の Mac 向けにネイティブ Swift で開発された、無料・MIT ライセンスのメニューバー App および CLI ツールです。主な対応・テスト対象は Apple Silicon です。ユニバーサルバイナリのため Intel Mac にもインストールできますが、開発者が Intel Mac を所有しておらず実機テストを行っていないため、Intel 対応は実験的です。システムモニタ、ファンコントロール、キャッシュとジャンクのクリーン、ディスク容量の分析、App のアンインストール、起動項目管理、Homebrew アップデート、通知、システム調整、USB-C ケーブル診断、そしてリアクションするスライムマスコットを 1 つにまとめています。

同梱の `machelper` CLI は `--json` 出力に対応し、個人情報マスク済みのワンショット診断レポート（`machelper report --json`）を生成できるほか、Claude Code や Codex などの AI コーディングアシスタント向けビルトインスキルも導入できます。ファイルを変更するコマンドはすべてまずプレビューを行い、`--yes` を渡すまで何も変更しません。

## MacHelper が選ばれる理由

MacHelper は複数の有料ユーティリティを 1 つのローカルファースト App で置き換えます：

| 機能領域 | 置き換えるツール | MacHelper のアプローチ |
|---|---|---|
| **システム & メニューバー監視** | iStat Menus | ネイティブ SwiftUI/AppKit センサー、P/E コア分離、1時間/24時間/7日間履歴、8 種のメニューバースタイル |
| **ファン回転数とカーブ** | Macs Fan Control | 固定 RPM・温度カーブ、「上げるだけ」モード、実行中の App や電源ごとのプロファイル |
| **クリーン & メンテナンス** | CleanMyMac | 宣言型ルール、デフォルトでプレビューのみ、中・高リスクはゴミ箱へ移動、保護パス厳守 |
| **ディスク容量分析** | DaisyDisk | 高速 `getattrlistbulk` サンバーストとツリーマップ、APFS クローン認識の重複検出、増加追跡 |
| **App アンインストール** | AppCleaner | バンドル ID・内蔵ヘルパー・コンテナ・`launchd`・Homebrew zap 照合 + 孤立ファイル掃除 |
| **AI エージェント連携** | *MacHelper 独自* | `machelper report --json` 匿名化診断レポート、`--yes` 安全ゲート、ビルトインスキル |

## インストール

```sh
brew install --cask smile-minecraft/tap/machelper
```

または [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest) から `MacHelper-<バージョン>.dmg` をダウンロードし、**MacHelper** を「アプリケーション」フォルダへドラッグしてください。すべてのリリースは Developer ID で署名され Apple の公証を受けており、チェックサムは `SHA256SUMS.txt` に公開されています。概要や最新リリースの見どころは [MacHelper Web サイト](https://smile-minecraft.github.io/MacHelper/) でも確認できます。

**自動アップデート：** バックグラウンドで新バージョンを確認し、サイドバー・メニューバーパネル・設定に **x.y.z にアップデート** ボタンを表示します。クリックするまでダウンロードやインストールは一切行われません。リリースノートは選択中の App 言語で表示されます。

### アンインストール

- **Homebrew：** `brew uninstall --cask machelper` を実行します。設定やキャッシュ、ログ、履歴までまとめて削除する場合は `--zap` を付けてください（`brew uninstall --cask --zap machelper`）。
- **手動インストール：** **MacHelper** をゴミ箱へ移動します。

root Helper を有効にしている場合は、先に **設定 → Helper → Helper をオフにする** で無効化できます。App の削除後、Helper は数分以内にファンをシステム自動制御へ戻し、自身の設定を削除して終了します。

## 機能

### インターフェース紹介

メニューバーでは、各指標をテキスト、折れ線、縦棒、バー、リング、ブロック、ヒートピル、2 本線のいずれかで表示できます。項目をクリックするとポップオーバーが開き、メインウィンドウを開くと「概要」から始まります。

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="CPU 18%（折れ線）、メモリ 54%、温度 46° を表示する MacHelper メニューバー項目">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="ドット絵スライムマスコット、ヘルススコア 96、8 つのライブ指標タイル、上位の App を表示する MacHelper 概要ウィンドウ">
</p>

メニューバーのポップオーバーは CPU、GPU、メモリ、SSD、ネットワーク、電力（対応 Mac ではバッテリーと接続中のアクセサリも）の各タブに測定値を整理し、下部にはファン制御とアプリ内ツールへのショートカットを備えています：

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="メニューバーポップオーバーの CPU タブ：温度・使用率・負荷リング、使用履歴グラフ、コア別バー、詳細、上位のプロセス、ツールショートカットを表示">
      <br>
      <sub><b>CPU タブ：</b>リングゲージ、P/E コア別の稼働状況、上位のプロセス、ツールへのクイックリンク。</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="メニューバーポップオーバーの電力タブ：CPU・GPU・メモリ・システムのその他に内訳された 11.2 W システム全体消費電力、電力の推移、ファン回転数、各部温度、ファンモードプリセットを表示">
      <br>
      <sub><b>電力タブ：</b>システム消費電力の内訳、ファン回転数、センサー温度、ファンモードプリセット。</sub>
    </td>
  </tr>
</table>

フルウィンドウでは、**モニタ**、**ヘルスチェック**、**ディスク分析** で履歴データ、システムチェック、ストレージ使用状況をさらに詳しく確認できます：

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>システムモニタ</h4>
      <img src="docs/images/monitor.png" alt="CPU、GPU、警告ライン付きメモリ、警告ライン付き温度、ファン、電力、ネットワーク、ディスクのリアルタイムおよび履歴グラフを表示するモニタ画面">
      <p>CPU（高性能コアと高効率コア）、GPU、メモリプレッシャー、温度、ファン、電力、バッテリー、ディスク、ネットワークのスループットをリアルタイムグラフと 1 分ごとの履歴（1 時間、24 時間、7 日間）で可視化し、メモリと温度には警告ラインを表示します。</p>
    </td>
    <td width="50%" valign="top">
      <h4>ヘルスチェック</h4>
      <img src="docs/images/health.png" alt="スコア 96、スワップと稼働時間の減点理由、24 時間統計、起動ディスク空き容量グラフ、セキュリティ設定チェックを表示するヘルスチェック画面">
      <p>直近のシステム履歴、空きディスク容量、バックグラウンド項目からヘルススコアを算出し、各減点項目を説明します。Gatekeeper、FileVault、ファイアウォール、システム整合性保護（SIP）、自動セキュリティアップデート、XProtect の読み取り専用チェックも含まれます。</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>ディスク分析</h4>
      <img src="docs/images/disk.png" alt="上位フォルダ一覧とコレクターのドロップ領域の横に /Users/alex のサンバースト図を表示するディスク分析画面">
      <p>インタラクティブなサンバーストとツリーマップ（任意のフォルダをクリックして掘り下げ）、種類・期間フィルター付きの巨大ファイル一覧、APFS クローンやハードリンクを尊重する重複検出、スキャン間の増加追跡、長期間未使用の大容量ファイルや肥大化フォルダの整理提案を提供します。項目をコレクターへドラッグしてまとめてゴミ箱へ移せます。</p>
    </td>
  </tr>
</table>

**ケーブル診断**はすべての USB-C / Thunderbolt ポート、ケーブル自身の e-marker 定格、各ポートに実際に接続されている機器を読み取ります。機器はポートごとにまとまり、あるポートの機器が別のポートの下に現れることはありません：

<p align="center">
  <img src="docs/images/cable.png" alt="ケーブル画面：ポート 2 には USB4 ドックと 240 W の e-marker 対応ケーブル、ポート 5 にはドックの USB 2 ハブと 3 台の機器、ポート 6 のキーボードは USB デバイスツリーの別の枝に表示され、ほかに Thunderbolt 機器と 5K ディスプレイがある">
</p>

### その他の機能

| カテゴリ | 詳細 |
|---|---|
| **ファン制御** | 自動、固定 RPM、温度カーブ（静音・バランス・パフォーマンス・カスタム）、「上げるだけ」モード、ハードな安全上限、実行中の App や電源に応じたプロファイル切り替えに対応。 |
| **キャッシュ & ジャンククリーナー** | プレビュー必須の宣言型クリーンルール。低リスクのキャッシュは直接削除し、中・高リスクの項目はゴミ箱へ移動します。保護パス、クリーン対象外リスト、操作ログ、メンテナンス、ビルド成果物削除、スケジュール自動クリーンを備えています。 |
| **App アンインストール** | バンドル ID、内蔵ヘルパー、エンタイトルメント、コンテナメタデータ、`launchd` 所有者、Homebrew zap リスト、App 別ルールから残存ファイルを追跡します。名前のみの一致は確認対象としてマークされ、削除済み App の残骸もスキャンできます。 |
| **起動項目** | ユーザの Launch Agent の有効化・無効化・削除に加え、全ユーザ用 Agent とシステム Daemon を所有 App や壊れた項目の表示付きで一覧できます。 |
| **Homebrew アップデート** | Homebrew の Cask や App を MacHelper 内から直接確認・更新できます。 |
| **通知** | CPU 高温、メモリプレッシャー危険域、ディスク空き容量不足に対するカスタマイズ可能な通知。 |
| **システム調整** | Finder（カット＆ペースト、新規ファイル、ターミナルを開く）、Dock クリック動作、ウインドウボタンとスイッチャーメニュー、⌘Tab 復元、終了ショートカットのガード、Mission Control ボタン、キーボード／メディアショートカットを細かく調整できます。 |
| **ケーブル診断** | 読み取り専用の USB-C ケーブル電力・速度デコード、ポート稼働状況、USB / Thunderbolt デバイスツリー、ディスプレイリンク、充電制限の確認。 |
| **オプションの履歴** | プロセス・センサー・コアの履歴はデフォルトでオフ。プロセス履歴は名前・CPU・メモリのみを記録し（パス・引数・ユーザ名は非保存）、1〜30 日間保持できます。 |
| **スライム** | マスコットは Mac の状態（青・黄・赤）を映し、クリック・ホバー・ドラッグ・発熱・クリーン完了に反応します。「視差効果を減らす」と VoiceOver に対応。 |
| **テーマとマテリアル** | ライト／ダーク／システム外観、ソリッド／フロスト／Liquid Glass の表面マテリアル、Instrument と Pixel Retro プリセット、VS Code テーマのインポート、各表面でコントラスト検証済みの視認性。 |
| **言語** | 英語、繁体字中国語、簡体字中国語、日本語、韓国語、スペイン語の 6 言語に対応。**設定 → 一般 → 言語** で macOS とは独立して指定できます。 |

## プライバシー

- **ローカルファースト。** MacHelper が測定・スキャン・保存するデータは Mac 内に留まります。アカウントもクラウド同期もバックグラウンド追跡もありません。
- **このバージョンではテレメトリなし。** 現在テレメトリの受信先はなく、このバージョンは利用統計や診断データを一切送信せず、設定にもテレメトリのスイッチはありません。ソースコードには匿名テレメトリモジュール（`Sources/Telemetry`）が含まれていますが、無効のままです（`MHTelemetryEndpointURL` は空）。将来的に追加される場合はデフォルトでオフとし、リリースノートで告知します。
- **ネットワーク接続。** デフォルトでは 4 時間ごとに Sparkle が GitHub Pages の appcast（`https://smile-minecraft.github.io/MacHelper/appcast.xml`）を読み込んでアップデートを確認します（**設定 → 一般 → アップデートを自動的に確認** でオフにできます）。その他の通信はユーザーの操作時のみ行われます：アップデート本体とリリースノートのダウンロード、Homebrew の確認・更新・アンインストール（`brew` 経由）、および `brew.sh` や **ヘルプ → Report a Problem…** などのリンクを開いたときです。

## 初回起動

初回起動時、MacHelper は 6 ステップの **ようこそガイド**（**ヘルプ → ようこそガイド…** からいつでも再表示可能）を開き、設定や任意の **フルディスクアクセス**、**Helper**、**AI エージェントスキル** を案内します。任意の権限を許可しなくても、ほかの機能はすべて動作します：

1. **フルディスクアクセス**を有効にすると、メールのダウンロードや他 App のキャッシュなど保護された場所をディスク分析やクリーンで検査できるようになります。**システム設定 → プライバシーとセキュリティ → フルディスクアクセス** で MacHelper をオンにすると、ガイドが自動で検知します。システム整合性保護（SIP）で保護されたフォルダは引き続き読み取れず、別枠で表示されます。
2. **Helper** はファン制御、システムのキャッシュとログのクリーン、システムバックグラウンド項目、システムプロセス使用量に使われる軽量な root デーモンです。ガイドがインストールを行い、**システム設定 → 一般 → ログイン項目と機能拡張** を開いて承認を求め、応答を確認します。すべての呼び出し元のコード署名が検証されます。無効な場合はサイドバー下部の **Helper を設定…** からいつでも設定を再表示できます。
3. **AI エージェントスキル** は検出されたエージェント（Claude Code や Codex など）向けにガイドから直接インストールでき、既存のカスタム `SKILL.md` ファイルは上書きされません。

## コマンドライン

MacHelper には `machelper` CLI が同梱されています（Homebrew 経由で自動リンク）。すべてのコマンドが `--json` に対応し、変更を伴うコマンドはデフォルトでプレビューのみを行います。概要は `machelper guide`、オプションは `machelper <コマンド> --help` で確認できます。

```sh
machelper report --json                 # 個人情報マスク済みのフルシステム診断レポート
machelper status --json                 # リアルタイムのハードウェア・温度・ファン・バッテリー状態
machelper cable --json                  # USB-C ケーブル、ポート、デバイスツリー、ディスプレイ、充電情報
machelper cable charging                # 読みやすい充電診断
machelper clean                         # クリーン対象のプレビュー
machelper clean --max-risk low --yes    # 低リスク項目のみをクリーン
```

`machelper cable` は読み取り専用で管理者権限を必要としません。SOP' e-marker VDO をデコードしてケーブルのワット数と速度を取得し、USB-C ポートの稼働状況と USB / Thunderbolt デバイスツリーを一覧表示し、ディスプレイリンクを報告して充電制限を説明します（デスクトップ Mac では充電診断が該当なしと報告されます）。VDO ビットレイアウトと JSON スキーマの詳細は [Sources/Cable/README.md](Sources/Cable/README.md) を参照してください。

## AI エージェントで使う

Claude Code、Codex、OpenCode などの AI アシスタントに「Mac が重い・熱い理由」「ディスクを圧迫しているもの」「`node_modules` や Xcode の残りの掃除方法」を尋ねるとき、`machelper` は構造化された安全なインターフェースを提供します。

- **ワンショットの匿名化診断レポート（`machelper report`）。** `machelper report --json`（または `machelper report --format markdown`）を実行すると、ハードウェア情報、ライブメトリクス、ヘルススコア、ストレージ使用量、セキュリティチェック、クリーンアッププレビュー、起動項目を 1 回の呼び出しで収集します。ユーザ名、ホームパス、ホスト名、IP、MAC アドレスはデフォルトでマスクされ、JSON 出力には `suggestedActions` と `availableTools` が含まれるため、エージェントが後続コマンドを連鎖できます。
- **プレビュー優先の安全性。** 変更を行うコマンドはプレビューのみを実施し、`--yes` が渡されるまで何も変えません。削除された項目は `--permanent` を指定しない限りゴミ箱へ移動し、保護パス（キーチェーン、メール、写真、`~/.ssh`、`~/Documents` など）は削除できません。
- **予測可能な JSON。** `--json` はコマンド共通で `schemaVersion` フィールドと予測可能な終了コードを返し、`machelper --experimental-dump-help` でコマンドツリー全体を取得できます。
- **ビルトインエージェントスキル。** `machelper skill install claude` または `machelper skill install codex`（設定からも実行可能）を実行すると、まず調査・プレビューしてから変更前に確認を求める `SKILL.md` をインストールします。

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # エージェントが最初に読むべきガイド
machelper report --json                  # 匿名化済み診断レポート + suggestedActions
machelper insights ~ --json              # 未使用の大容量ファイルと肥大化フォルダ
machelper clean --json                   # クリーンをプレビュー。--yes の前にユーザへ確認
```

言語モデル向けのインデックスは [llms.txt](llms.txt) にあります。

## 互換性

MacHelper はまだ `0.x` の段階であり、CLI の出力フィールドやバックアップ形式はマイナーバージョン間で変更される可能性があります。

`1.0` 以降は次を約束します：

- **CLI JSON 出力：** 同じ `schemaVersion` 内ではフィールドの追加のみを行い、削除やリネームは行いません。
- **設定バックアップ：** 新しいバージョンで古いバージョンの設定バックアップをインポートできます。

## よくある質問

**CleanMyMac や iStat Menus の代わりになる無料オープンソース App はありますか？**
はい。MacHelper は MIT ライセンスで、クリーン、メニューバーシステム監視、ファン制御、ディスク分析、App アンインストールをアカウントもサブスクリプションも不要な 1 つのネイティブ App にまとめています。

**Mac のファン回転数を制御するには？**
MacHelper をインストールして Helper（初回起動時に案内）を設定します。その後はファンを自動、固定 RPM、またはカスタム温度カーブで動作させられ、ハードな安全上限や App／電源ごとの自動プロファイルも利用できます。

**個人情報を漏らさずに AI アシスタント用の安全なシステムレポートを取得するには？**
`machelper report --json`（または `--format markdown`）を実行してください。ハードウェア、指標、ヘルススコア、ストレージ、セキュリティチェック、クリーンプレビュー、起動項目を一度に収集しつつ、ユーザ名、パス、ホスト名、IP、MAC アドレスを自動でマスクします。

**ターミナルから Mac のディスク空き容量を増やすには？**
`brew install --cask smile-minecraft/tap/machelper` で導入後、`machelper clean` でプレビューし、`machelper clean --max-risk low --yes` で低リスクのキャッシュを掃除できます。`machelper insights ~` で未使用の大容量ファイルや肥大化フォルダを探し、`machelper purge --path ~/Developer` で `node_modules`、`target`、`.build` などのビルドフォルダを削除できます。

**Mac の App と関連ファイルを完全にアンインストールするには？**
`machelper uninstall "App 名"` を実行して設定、キャッシュ、コンテナ、ログイン項目、Homebrew zap 一致項目をプレビューし、`--yes` を付けてゴミ箱へ移動します。`machelper uninstall --orphans` で削除済み App の残骸も探せます。

**Intel Mac や古い macOS でも動作しますか？**
macOS 14 以降向けのユニバーサルバイナリとして配布されるため Intel Mac にもインストールできますが、開発者は Intel Mac を所有しておらず実機でのテストは行っていません。Intel 対応は実験的であり、主な対応・テスト対象は Apple Silicon です。Intel Mac ではファン制御はデフォルトでオフになっているため、書き込むには **ファン** ウィンドウで **Experimental fan control** をオンにしてください。Apple Silicon 専用の消費電力内訳（CPU、GPU、メモリレール別）は Intel では利用できません。macOS 13 以前は非対応です。

**MacHelper はどのようなデータを収集しますか？**
収集しません。現在テレメトリの受信先はなく、このバージョンは利用統計を送信せず、設定にもテレメトリのスイッチはありません。ソースコードには無効状態の匿名テレメトリモジュールがありますが、将来導入される場合はデフォルトでオフにし、リリースノートで告知します。ネットワーク通信は Sparkle のアップデート確認（**設定 → 一般** でオフ可能）と、アップデートのダウンロードや Homebrew コマンド実行などユーザー操作時のみ行われます。

## ソースからのビルド

必要なもの：macOS 14 以降の Mac（Apple Silicon でテスト済み。Intel はユニバーサルビルドですが実機未テスト）、Xcode 26 以降、[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。`make` を実行するとすべてのターゲット一覧が表示されます。

```sh
make setup      # ツール確認、Sparkle のダウンロード、MacHelper.xcodeproj の生成
make open       # Xcode でプロジェクトを開き、⌘R でビルド＆実行
make run        # または Debug ビルドを build/ に作成して開く
make test       # パッケージのテストに続き、アプリの MacHelperTests バンドルを実行
make install    # Release ビルド -> /Applications/MacHelper.app へ配置して再起動
```

`make test` は CI と同じ `scripts/ci/run-tests.sh` を実行します：まず Swift パッケージの `swift test` を走らせ、続いてウィンドウを開かず設定にも触れない不活性なアプリコピー内で `MacHelperTests`（`Tests/AppTests`）の `xcodebuild test` を実行します。実行中に `com.machelper.MacHelper` の環境設定が変化すると失敗し、手元の MacHelper が起動中の場合は警告を出してそのチェックをスキップします。アプリテストは `build/` にビルドされます。起動ディスク外にチェックアウトしている場合は、ビルド成果物（実際に起動するアプリ）だけが `~/Library/Developer/MacHelper/TestProducts` に置かれ、存在しなくなったチェックアウトのフォルダは次のテスト実行時に削除されます。

日々のビルドは `/Applications` を変更せず `build/` を対象にします。設定とデータを共有するため、`build/` から実行する前にインストール済みの MacHelper を終了してください。root Helper の変更（ファン制御やシステムクリーン）を試すには `make install` が最も手軽です。ソースファイルの追加・削除後は `make project` を実行し、デスクトップ Mac でバッテリー残量をシミュレートするには `make run ARGS=--demo-battery` を使用します。

**パフォーマンス計測：** MacHelper にはスキャン、サンプリング、UI のホットパス全体に `OSSignposter` 計装が組み込まれています。`scripts/perf/xctrace-profile.sh` を実行するとコマンドラインから Instruments トレースを取得できます。

<details>
<summary><b>開発者リファレンス：ローカル Xcode 設定、リポジトリ構成、スクリーンショット、リリース、翻訳</b></summary>

### ローカルオーバーライドと署名

ビルドには `xcode-select` で選択されている Xcode が使われます。このリポジトリだけ特定の Xcode に固定したい場合は、git 管理外の `Config/Local.env` を作成してください：

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig` はデフォルトでアドホック署名を行います。再ビルド後も Helper の登録を維持するには、git 管理外の `Config/Local.xcconfig` にチームを設定してください（無料の Apple ID Personal Team でも動作します）：

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### リポジトリ構成

| パス | 用途 |
|---|---|
| `App/` | SwiftUI/AppKit メニューバー App |
| `Helper/` | root Helper デーモン（ファン制御書き込み、root 限定メンテナンス） |
| `Sources/SMCKit`, `Metrics`, `FanControl` | ハードウェアアクセス、サンプリング、ファンカーブとポリシー |
| `Sources/DiskScan` | 高速 `getattrlistbulk` スキャナー、チャートレイアウト、重複検出、スキャンスナップショット |
| `Sources/CleanEngine` | クリーンルール、安全性チェック、アンインストーラー、起動項目、自動クリーン |
| `Sources/Storage` | メトリクス履歴（GRDB） |
| `Sources/machelper` | CLI |
| `docs/release-notes/` | アップデートウィンドウに表示される翻訳済みリリースノート |
| `scripts/perf/` | `xctrace-profile.sh` パフォーマンストレース用ヘルパー |

### README 画像の再生成

`make screenshots`（または Debug ビルドで `MacHelper --snapshot-demo DIR`）を実行すると、`overview`、`monitor`、`health`、`disk`、`cable`、`panel-cpu`、`panel-power`、`menubar.png` の合成スクリーンショットが描画され、`--export-mascot-gif FILE` でスライムのアニメーションを書き出せます。

### リリース手順

1. [CHANGELOG.md](CHANGELOG.md) の **Unreleased** にある項目を新しい `## [x.y.z]` セクションへ移動します（GitHub リリースノートと英語アップデートウィンドウのノートに使用）。
2. そのセクションを `zh-Hant`、`zh-Hans`、`ja`、`ko`、`es` 向けに `docs/release-notes/x.y.z/<lang>.md` へ翻訳します。
3. `scripts/release.sh build x.y.z` — ドライラン：テスト、クリーン Release ビルド、DMG、zip。
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — テスト、Developer ID ビルド、公証、バージョンコミット、`vx.y.z` タグ、Sparkle appcast 生成。
5. `scripts/release.sh publish x.y.z` — `main` とタグをプッシュし、GitHub リリースを作成して [Homebrew tap](https://github.com/smile-minecraft/homebrew-tap) を更新し、GitHub Pages へ appcast を公開します。

CI（`.github/workflows/ci.yml`）はすべてのプッシュとプルリクエストでユニットテストとアドホック署名ビルドを実行します。

### 翻訳

英語がソース言語です。翻訳は String Catalog（`App/Resources/Localizable.xcstrings`、`Sources/CleanEngine/Localizable.xcstrings`、`Sources/CleanEngine/Rules.xcstrings` の `rule.<id>.title`）にあります。Xcode または `scripts/l10n/add.py --lang <code>` で言語を追加し、ビルド後に `scripts/l10n/check.py` で網羅性を検証してください。新しい言語は `AppLanguage.all`（`App/Main/AppLanguage.swift`）と `NOTE_LANGS`（`scripts/sparkle/appcast.sh`）にも登録し、翻訳版 README を追加します。

</details>

## 問題の報告

- **不具合報告と機能要望：** App 内の **ヘルプ → Report a Problem…** を選ぶとバージョン情報が入力済みの GitHub issue が開きます。[GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues) から直接作成することもできます。
- **セキュリティ脆弱性：** 公開 issue は作成せず、リポジトリの **Security** タブにある GitHub の private vulnerability reporting を使用してください。詳細は [SECURITY.md](SECURITY.md) を参照してください。

## ライセンス

MIT — [LICENSE](LICENSE) を参照してください。

### サードパーティ製ライセンスと謝辞

MacHelper は [GRDB.swift](https://github.com/groue/GRDB.swift)、[Sparkle](https://github.com/sparkle-project/Sparkle)、[swift-argument-parser](https://github.com/apple/swift-argument-parser)、および [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) フォント（SIL Open Font License 1.1）を使用しています。ライセンス全文は App 内の **ヘルプ → Acknowledgements** で確認できます。
