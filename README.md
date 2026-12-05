# TapAside

Auto-tap macOS windows in the background without stealing your cursor. Designed especially for iPhone Mirroring.

## Features

- **Background input:** Sends taps and gestures without moving your real mouse cursor or switching the front app, so you can keep using your Mac while it runs. For apps that ignore background input, **Compatibility** mode moves the cursor only at the moment of each tap and puts it back.
- **Made for iPhone Mirroring and any macOS window:** Works with regular macOS app windows and is designed especially for controlling your iPhone through iPhone Mirroring.
- **Window-anchored tap points:** White numbered circles stick to the window they are placed on, follow window moves and resizes (scaling with window size in iPhone Mirroring), and keep tapping that window even when other windows cover it (Background mode; in Compatibility mode the spot must be visible).
- **Four per-circle actions:** Configure each circle as **Tap**, **Hold** (long press), **Swipe** (press-drag), or **Scroll** (two-finger scroll), with an optional **Then wait** pause to build timed sequences.
- **Two control panels + menu bar:** Switch between a thin vertical Compact view and an Expanded view with full settings, or control runs and presets from the menu bar.
- **Live edits while paused:** Reposition circles or end rings, add or remove circles, and change actions or run settings while paused, then resume without losing completed taps.
- **Presets:** Save, load, overwrite, and delete named setups of circles and settings.
- **Bilingual UI:** English and Japanese interface that follows your macOS preferred language.

## Requirements

- macOS 14 or later
- iPhone Mirroring itself requires macOS 15 or later and a supported Mac and iPhone (Apple's requirement)
- Intel or Apple silicon Mac

## Install

1. Download `TapAside-x.y.z.dmg` (or `.zip`) from the [Releases](../../releases) page.
2. Drag **TapAside** into your **Applications** folder.
3. Open **TapAside**. The app is not notarized by Apple (the developer is not enrolled in the Apple Developer Program), so macOS blocks it the first time:
   - Click **Done** on the warning, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the TapAside message, then confirm.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/TapAside.app`
4. Grant the required permission (see below).

Updating: because the app is ad-hoc signed, macOS may forget the permission after you replace it with a new version. If taps stop working after an update, turn TapAside off and on again in the permission list (or remove it with **−** and add it again).

TapAside is not available on the Mac App Store (see [Limitations](#limitations)).

## First launch: permission

TapAside requires Accessibility permission so it can send input to other app windows. No other permissions are required (Notifications are optional).

1. Launch **TapAside**. macOS will prompt you for permission on first launch.
2. Open **Privacy & Security** in macOS settings.
3. Find **System and app protection override** (システムとアプリの保護の上書き) on recent macOS, or **Accessibility** on older versions.
4. Turn **TapAside** on.
5. *(Optional)* The first time you start a run, macOS will ask for **Notifications** permission so TapAside can notify you when a run finishes or stops due to a problem.

## How to use

### Place circles

- Tap points appear as white numbered circles.
- Click `+` to add a circle and drag it onto the target window.
- Click a circle to select it, then click `−` to remove it (or click the trash button in Expanded view to remove all circles).
- Each circle remembers its position inside the window it is placed on and moves with the window if you drag or resize it (in iPhone Mirroring, positions scale with the window size). Taps still go to that window even if other windows cover it (Background mode; in Compatibility mode the spot must be visible).

### Choose actions per circle

Click any circle to select it, then configure its action in the **Expanded view**:

- **Tap:** Single tap or click.
- **Hold:** Long press for a set duration (ms).
- **Swipe:** Press-drag gesture—useful for actions like flipping home screen pages. Set a direction (8 preset directions, or drag the end ring for a free direction), distance (pt), and duration (ms). A faint arrow shows the direction and a dot runs along it while sending.
- **Scroll:** Two-finger scroll—useful for reading web pages and lists. In iPhone Mirroring, a press-drag on text selects text, so use **Scroll** there instead of **Swipe**. Supports the same direction (8 directions or free via the end ring), distance (pt), duration (ms), and arrow/dot indicator as Swipe.
- **Then wait (ms):** Adds a pause after that circle's action so you can build sequences such as tap A → wait 2 s → tap B.

### Run, pause, and stop

TapAside provides two control panels:

- **Compact view** (thin vertical bar): `+` (add circle), `−` (remove selected circle), `▶` (start/pause), `■` (stop), tap count, and Expanded view button.
- **Expanded view:** All Compact view buttons plus trash (remove all circles), minimize, `✕` (quit), and all settings.

Colors: the ▶ button is **green** when it will start or resume; the ■ stop button turns **red** while a run is active (gray when idle). While running, the panel border and the menu bar icon turn green.

**Editing while paused:** While paused, you can move circles and end rings, add or remove circles, change per-circle actions, and update repeat count, interval, safety cap, time limit, or input mode. Resuming continues with the new values and keeps your completed tap count.

### Keyboard shortcuts

- **Esc:** Stops immediately anytime while running and cancels a swipe, scroll, or hold in progress. Registered as a global hotkey only while a run is active.
- **Space:** Starts, pauses, or resumes while the pointer is over a TapAside panel.

### Presets

In Expanded view, save your current circles and settings as a named preset. You can load, overwrite, or delete saved presets while stopped.

### Menu bar

Use the menu bar icon to start, pause, or stop a run, switch presets, show the control panels, or quit TapAside. The menu bar icon turns green while running.

## Settings reference

| Setting | Scope | Description |
| --- | --- | --- |
| **Repeat** | Global | How many times to go through all placed circles (each circle does its own action: tap, hold, swipe, or scroll). |
| **Interval** | Global | Delay in milliseconds between taps (minimum `10 ms`). |
| **Safety cap** | Global | Maximum total taps allowed (up to `100,000`). A run refuses to start if `repeat × circles` exceeds this cap. |
| **Start delay** | Global | Optional countdown in seconds before tapping begins. |
| **Time limit** | Global | Maximum run duration in minutes (`0` = off). |
| **Input** | Global | **Background** (default; does not move the cursor or change the front app) or **Compatibility** (for apps that ignore background input; moves the cursor only at the moment of each tap and puts it back). |
| **Presets** | Global | Save, load, overwrite, or delete named setups containing circles and settings. |
| **Action** | Per circle | **Tap**, **Hold** (long press), **Swipe** (press-drag), or **Scroll** (two-finger scroll). |
| **Hold** | Per circle (Hold) | How long to hold the press, in milliseconds. |
| **Direction** | Per circle (Swipe / Scroll) | Choose from 8 directions or set freely by dragging the end ring. |
| **Distance** | Per circle (Swipe / Scroll) | Gesture distance in points (`pt`). |
| **Duration** | Per circle (Swipe / Scroll) | Gesture duration in milliseconds (`ms`). |
| **Then wait** | Per circle | Pause in milliseconds after that circle's action finishes. |

## Safety

- **Instant stop:** Press `Esc` anytime while running to stop and cancel any swipe, scroll, or hold in progress (global hotkey is only registered during active runs).
- **Quick panel control:** Press `Space` while the pointer is over a TapAside panel to start, pause, or resume.
- **Built-in limits:** Configurable **Safety cap** (up to 100,000; refuses to start if `repeat × circles` exceeds it), **Repeat** up to 1,000,000, **Interval** from `10 ms` up to 3,600,000 ms, **Time limit** up to 1,440 min, swipe/scroll/hold length up to 10,000 ms, and optional **Start delay** countdown.
- **Automatic stop:** Runs stop automatically when the target window closes, a circle ends up outside its window, iPhone Mirroring disconnects (detects the "connection interrupted" screen), the time limit is reached, or all taps are finished.
- **Mouse-drag protection:** In Background mode, new actions wait while you hold down the real mouse button, so dragging windows is not interrupted.
- **Notifications:** Sends a macOS notification when a run finishes or stops because of a problem (requires optional Notifications permission, requested the first time you start).

## Privacy

- No network access at all.
- No analytics or tracking.
- No data ever leaves your Mac.
- Settings are stored locally in the app's preferences.

## Limitations

- Background input uses private macOS (SkyLight) interfaces, so a future macOS update could break it. If background input stops working, switch **Input** to **Compatibility**.
- Because of those private interfaces, TapAside is not available on the Mac App Store.
- Use TapAside responsibly and follow the terms of the apps you automate.

## Build from source

- **Local development build (ad-hoc signed by default):**
  ```sh
  ./build.sh
  ```
- **Release build (universal `.zip` and `.dmg` in `dist/`):**
  ```sh
  ./release.sh
  ```
  Without `DEV_ID` it is ad-hoc signed and not notarized. With `DEV_ID` and `NOTARY_PROFILE` it is Developer ID signed and notarized; see the comments at the top of `release.sh`.

## License

MIT License. See `LICENSE`.

---

## 日本語

macOS のアプリウィンドウに対してバックグラウンドで自動タップ・クリックを行うアプリです。特に iPhone ミラーリング（Mac から iPhone を操作する機能）向けに作られていますが、通常の macOS アプリのウィンドウで使えます。

### 機能

- **バックグラウンド入力：** 実際のマウスカーソルを動かさず、最前面のアプリも切り替えないまま入力を送れるため、実行中でもそのまま Mac で作業できます。バックグラウンド入力を受け付けないアプリ向けに、押す瞬間だけカーソルを動かして戻す「**互換モード**」も用意しています。
- **iPhone ミラーリングをはじめ、通常のウィンドウに対応：** iPhone ミラーリングでの操作を想定して設計されていますが、他の通常の macOS アプリのウィンドウでも動作します。
- **ウィンドウに追従するタップ地点：** 白い番号付きの丸（タップ地点）は、置いたウィンドウ内の位置を記憶して張り付きます。ウィンドウを移動・リサイズしても追従し（iPhone ミラーリングではウィンドウサイズに合わせて拡大縮小）、他のウィンドウに隠れていても対象のウィンドウへ入力が届きます（送り方がバックグラウンドのとき。互換モードでは押す場所が見えている必要があります）。
- **丸ごとに選べる4種類のアクション：** **タップ** / **長押し** / **スワイプ** / **スクロール** を丸ごとに設定できます。**次まで ◯ms 待つ** を組み合わせれば、待機時間を挟んだ連続操作も組めます。
- **2種類のコントロールパネルとメニューバー操作：** 細長い縦型の最小表示と、設定を含む詳細表示を切り替えられるほか、メニューバーからも操作できます。
- **一時停止中の編集に対応：** 一時停止中に丸や終点リングを動かしたり、丸の追加・削除、アクションや各種設定を変更したりでき、再開すると完了済みのタップ数を引き継いだまま新しい設定で続行します。
- **プリセット：** 丸の配置と設定をセットにして名前付きで保存・読み込み・上書き・削除できます。
- **日英バイリンガル UI：** macOS の優先言語に合わせて日本語・英語 UI が切り替わります。

### 動作環境

- macOS 14 以降
- iPhone ミラーリング自体は macOS 15 以降と対応する Mac・iPhone が必要です（Apple の要件）
- Intel Mac / Apple シリコン Mac 対応

### インストール

1. [Releases](../../releases) ページから `TapAside-x.y.z.dmg`（または `.zip`）をダウンロードします。
2. **TapAside** を **アプリケーション** フォルダにドラッグします。
3. **TapAside** を開きます。Apple の公証を受けていない（開発者が Apple Developer Program に未登録の）ため、初回は macOS に止められます。
   - 警告で **完了** を押し、**システム設定 → プライバシーとセキュリティ** を開いて下のほうにある TapAside の **このまま開く** を押し、確認します。
   - またはターミナルで：`xattr -dr com.apple.quarantine /Applications/TapAside.app`
4. 必要な権限を許可します（次の手順を参照してください）。

更新するとき：署名が簡易的なため、新しい版に置き換えると macOS が権限を忘れることがあります。更新後にタップが効かなくなったら、権限の一覧で TapAside をいったんオフにしてオンに戻してください（または **−** で消して追加し直します）。

Mac App Store では配信していません（詳しくは「[制限事項・注意点](#制限事項注意点)」をご覧ください）。

### 初回起動：権限の設定

他のアプリウィンドウへ入力を送るため、アクセシビリティ権限が必要です。その他の権限は不要です（通知のみ任意です）。

1. **TapAside** を起動すると、初回起動時に macOS から権限の許可を求められます。
2. macOS の **プライバシーとセキュリティ** を開きます。
3. 最近の macOS では「**システムとアプリの保護の上書き**」、それ以前のバージョンでは「**アクセシビリティ**」を開きます。
4. 一覧で **TapAside** をオンにします。
5. （任意）最初に実行を開始するとき、macOS から通知の許可を求められます。完了時やトラブルによる停止時に通知を受け取りたい場合は許可してください。

### 使い方

#### 丸（タップ地点）を置く

- 白い番号付きの丸がタップ地点になります。
- `+` ボタンで丸を追加し、対象のウィンドウ上へドラッグして配置します。
- 丸をクリックして選択し、`−` ボタンで削除できます（詳細表示のゴミ箱ボタンで、すべての丸をまとめて削除できます）。
- それぞれの丸は配置したウィンドウ内の位置を記憶し、ウィンドウを移動したりサイズを変えたりしても追従します（iPhone ミラーリングではウィンドウサイズに合わせてスケールします）。他のウィンドウで覆われていても、元のウィンドウにタップが送られます（送り方がバックグラウンドのとき。互換モードでは押す場所が見えている必要があります）。

#### 丸ごとにアクションを選ぶ

丸をクリックして選択し、詳細表示からアクションを設定します。

- **タップ：** 通常のタップ・クリックを行います。
- **長押し：** 指定した**押す時間**（ms）だけ押し続けます。
- **スワイプ：** 押しながらドラッグする操作です（ホーム画面のページ送りなどに便利です）。**方向**（8方向、または終点リングをドラッグして自由な方向）、**距離**（pt）、**かける時間**（ms）を設定できます。薄い矢印で方向が表示され、送信中は矢印に沿って点が動きます。
- **スクロール：** 2本指スクロールです（Web ページやリストの閲覧に便利です）。iPhone ミラーリングではテキスト上をドラッグするとテキスト選択になってしまうため、その場合はスワイプではなく**スクロール**を使ってください。スワイプと同様に**方向**（8方向または終点リングで自由指定）、**距離**（pt）、**かける時間**（ms）を設定でき、薄い矢印と動く点で動作が確認できます。
- **次まで ◯ms 待つ：** その丸のアクション後に待機時間を入れられます。「A をタップ → 2 秒待つ → B をタップ」といった連続動作が作れます。

#### 実行・一時停止・停止

コントロールパネルは2種類あります。

- **最小表示**（細長い縦型バー）：`+`（丸を追加）、`−`（選択中の丸を削除）、`▶`（開始 / 一時停止）、`■`（停止）、タップ回数表示、詳細表示ボタン。
- **詳細表示：** 最小表示のボタンに加え、ゴミ箱（全削除）、最小化、`✕`（終了）、および各種設定。

色の意味：▶ ボタンは開始・再開できるとき**緑**、■ 停止ボタンは実行中・一時停止中に**赤**（待機中はグレー）。実行中はパネルの枠とメニューバーのアイコンが緑になります。

**一時停止中の編集：** 一時停止中は、丸や終点リングの移動、丸の追加・削除、アクションの変更、さらに**繰り返し**・**間隔**・**安全上限**・**時間制限**・**送り方**の変更ができます。再開すると、すでに完了したタップ数を保持したまま新しい値で続行します。

#### キーボード操作（Esc と Space）

- **Esc：** 実行中ならいつでも即座に停止でき、進行中のスワイプ・スクロール・長押しもキャンセルされます（グローバルホットキーとして動作し、実行中のみ登録されます）。
- **Space：** マウスポインタが TapAside のパネル上にあるとき、開始・一時停止・再開を切り替えられます。

#### プリセット

詳細表示の**プリセット**から、丸の配置と設定をまとめて名前付きで保存できます。停止中は、保存したプリセットの読み込み・上書き・削除ができます。

#### メニューバー

メニューバーアイコンから、開始・一時停止・停止、**プリセット**の切り替え、パネルの表示、終了を行えます。実行中はメニューバーアイコンが緑色に変わります。

### 設定リファレンス

| 設定項目 | 対象 | 内容 |
| --- | --- | --- |
| **繰り返し** | 全体 | 配置したすべての丸を何回くり返すかを設定します（丸ごとのアクション：タップ・長押し・スワイプ・スクロール）。 |
| **間隔** | 全体 | 入力同士の間隔（ms、最小 `10 ms`）。 |
| **安全上限** | 全体 | 合計タップ数の上限（最大 `100,000`）。`繰り返し × 丸の数` が上限を超える場合は開始できません。 |
| **開始待ち** | 全体 | 実行開始前のカウントダウン待機時間（秒）。 |
| **時間制限** | 全体 | 自動停止するまでの実行時間（分、`0` でオフ）。 |
| **送り方** | 全体 | **バックグラウンド**（標準。カーソルも最前面のアプリも変えない）または **互換モード**（バックグラウンド入力に反応しないアプリ用。押す瞬間だけカーソルを動かして戻す）。 |
| **プリセット** | 全体 | 丸の配置と設定の組み合わせを名前付きで保存・読み込み・上書き・削除します。 |
| **アクション** | 丸ごと | **タップ** / **長押し** / **スワイプ** / **スクロール** から選択します。 |
| **押す時間** | 丸ごと（長押し） | 長押しする時間（ms）。 |
| **方向** | 丸ごと（スワイプ / スクロール） | 8方向から選ぶか、終点リングをドラッグして自由に指定します。 |
| **距離** | 丸ごと（スワイプ / スクロール） | ジェスチャーの移動距離（pt）。 |
| **かける時間** | 丸ごと（スワイプ / スクロール） | ジェスチャーにかける時間（ms）。 |
| **次まで ◯ms 待つ** | 丸ごと | その丸のアクション完了後に挟む待機時間（ms）。 |

### 安全機能

- **いつでも Esc で停止：** 実行中はどのアプリを使っていても `Esc` キーで即停止でき、進行中のスワイプ・スクロール・長押しもキャンセルされます（実行中のみグローバルホットキーとして登録されます）。
- **パネル上での Space 操作：** TapAside のパネル上にポインタがある状態で `Space` キーを押すと、開始・一時停止・再開できます。
- **暴走防止のリミット：** **安全上限**（最大 100,000、`繰り返し × 丸の数` が超えると開始不可）、**繰り返し**最大 1,000,000、**間隔** `10 ms`〜3,600,000 ms、**時間制限**最大 1,440 分、スワイプ・スクロール・長押しの時間最大 10,000 ms、任意の**開始待ち**カウントダウンを備えています。
- **自動停止：** 対象ウィンドウが閉じたとき、丸がウィンドウの外に出てしまったとき、iPhone ミラーリングが切断されたとき（「接続が中断されました」画面を検出）、**時間制限**に達したとき、またはすべてのタップが完了したときに自動で停止します。
- **マウス操作の保護：** 送り方がバックグラウンドのときは、実際のマウスボタンを押している間は次の動作を待つため、ウィンドウのドラッグなどが邪魔されません。
- **通知：** 実行が完了したときや問題で停止したときに通知でお知らせします（初回開始時に macOS から通知の許可を確認されます）。

### プライバシー

- ネットワーク通信は一切行いません。
- アクセス解析やトラッキングはありません。
- Mac の外にデータが送信されることはありません。
- 設定はすべてアプリ内のローカル環境設定に保存されます。

### 制限事項・注意点

- **バックグラウンド**の送り方は macOS の非公開インターフェース（SkyLight）を利用しているため、今後の macOS アップデートで動作しなくなる可能性があります。バックグラウンド入力が効かなくなった場合は、**送り方**を**互換モード**に切り替えてお試しください。
- 同じ理由により、Mac App Store での配信は行っていません。
- 自動化の対象となる各アプリの利用規約を守り、責任を持ってご利用ください。

### ソースからのビルド

- **ローカル開発ビルド（既定は簡易署名 / ad-hoc）：**
  ```sh
  ./build.sh
  ```
- **リリースビルド（Intel / Apple シリコン両対応の `.zip` と `.dmg` を `dist/` に作成）：**
  ```sh
  ./release.sh
  ```
  `DEV_ID` を指定しなければ簡易署名・公証なし、`DEV_ID` と `NOTARY_PROFILE` を指定すれば Developer ID 署名・公証つきになります。詳しくは `release.sh` 先頭のコメントを参照してください。

### ライセンス

MIT ライセンスです。詳細は `LICENSE` を参照してください。
