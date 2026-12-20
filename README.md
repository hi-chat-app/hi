# hi!（ひまな誰かと、こんにちは。）— はじめての設定

> ✅ 2026/12/6：Supabase プロジェクト「hi」（東京・無料プラン）は作成済み、データベースも設定済み、config.js も記入済みです。
> 残りは **手順3（ゲストのログインをオン）** と **手順5（GitHub Pagesに置く）** だけです。

デモ版（自動応答）との違い：**本物の人どうしで、文字のメッセージがリアルタイムで届きます。**
裏側のサーバーには Supabase（無料枠あり）を使います。

## 入っているファイル

| ファイル | 役割 |
|---|---|
| `index.html` | アプリ本体 |
| `config.js` | Supabase の住所とキーを書くところ（**ここだけ自分で書きかえる**） |
| `supabase.sql` | データベースの設計図。Supabase に1回貼って実行する |
| `sw.js` / `manifest.json` / `icons/` | ホーム画面に追加・オフライン用（前と同じ） |

## 設定の手順（30分くらい）

### 1. Supabase のプロジェクトを作る
1. https://supabase.com で「Start your project」→ GitHub アカウントなどで登録
2. 「New project」。名前は `hi`、Region は **Northeast Asia (Tokyo)**、Database Password は自分で決めてメモしておく
3. 作成が終わるまで1〜2分待つ

### 2. データベースを作る（コピペして実行するだけ）
1. 左のメニュー「SQL Editor」→「New query」
2. `supabase.sql` の中身を全部コピーして貼り付け →「Run」
3. 下に「Success. No rows returned」と出ればOK（何度実行しても大丈夫）

（写真・動画・声の置き場所「media」も、このSQLで一緒に作られます。1つ1MBまで）

### 3. ゲストでログインできるようにする
1. 左のメニュー「Authentication」→「Sign In / Providers」
2. **「Allow anonymous sign-ins」をオン** →「Save」

（メールアドレスなしで、すぐ始められる「ゲスト」の仕組みです。メール登録は次の段階で足します）

### 4. config.js に住所とキーを書く
1. 画面上の「Connect」ボタン、または「Project Settings」→「API Keys」を開く
2. **Project URL**（`https://〇〇〇.supabase.co`）と **Publishable key**（`sb_publishable_…`。古いプロジェクトでは anon key）をコピー
3. `config.js` の `YOUR-PROJECT…` と `YOUR-ANON-KEY` のところに貼る

⚠️ **secret key（service_role）は絶対に config.js に入れないこと。** これは「何でもできる鍵」です。
Publishable / anon キーは公開して大丈夫です（データベース側の見せてよい範囲＝RLS で守っています）。

### 5. GitHub Pages に置く
前回と同じ手順です。リポジトリに、このフォルダの中身を全部アップロード →「Settings」→「Pages」で公開。

### 6. 2人で試す
- スマホ2台（または、スマホとパソコン）で同じURLを開く
- ⚠️ 同じブラウザの2つのタブは「同じ人」になります。パソコン1台で試すなら、片方を**シークレットウィンドウ**にしてください
- 両方で年齢確認 → プロフィール作成 →「つながる」
- 相手が一覧に出たら押して、メッセージを送る → もう片方にすぐ届けば成功 🎉
- お互いが♡を押すと友達になります

## できること・まだのこと

| できる | まだ |
|---|---|
| 本物の人との文字チャット（すぐ届く） | 写真・声・動画を「知らない人」に送る（友達だけにしている） |
| いま話せる人（5分以内に開いた人）の一覧・住む場所と性別の絞り込み | プロフィール写真を相手に見せる（今は自分の端末だけ） |
| ♡が一致したら友達 | メール登録（今はゲスト。ブラウザのデータを消すとアカウントも消える） |
| 友達どうしで写真（200KB以下に縮める）・15秒までの動画・10秒の声。受け取った側は押したときだけ読み込む | 届いた写真の自動チェック（不適切な画像の検出） |
| ブロック・通報（3人から通報で自動一時停止） | 未読の数を正確に残す |
| 送りすぎ防止（1分に20通まで）・個人情報の送信前チェック | 自動翻訳 |

## 写真・動画・声は3日で自動的に消える

- 毎日 日本時間 3:17 に、Supabase の中で自動削除が動きます。
- 動画は15秒まで・1本約1MB。短いほどきれいに送れます（3秒なら「きれい」、15秒なら「かるめ」）。写真フォルダの動画も、アプリの中で自動で作り直して送れます。
- 消えるもの：送ってから3日たった写真・動画・声と、どのメッセージにも使われていない1日以上前のファイル（アカウントを消した人の写真など）。
- 会話の中では「📷 写真（3日たったので消えました）」と表示が変わります。文字のメッセージは消えません。
- 仕組み：`supabase/functions/expire-media/index.ts`（消す処理）と、`supabase.sql` の最後の部分（対象を探す関数・毎日の予約）。
- 動いたかどうかは、SQL Editor で次を実行すると見られます：

```sql
select start_time, status, return_message from cron.job_run_details order by start_time desc limit 5;
```

## 週末の見回り（SQL Editor に貼って Run）

```sql
-- 通報の一覧（新しい順）
select r.created_at, a.name as 通報した人, b.name as 通報された人, r.reason, b.suspended as 停止中
from reports r join profiles a on a.id = r.reporter join profiles b on b.id = r.reported
order by r.created_at desc;

-- 一時停止を解除する（名前を書きかえる）
update profiles set suspended = false where name = 'ここに名前';

-- 追放する（アカウントごと消す。id は上の一覧で確認）
delete from auth.users where id = 'ここにid';
```

## 注意

- **年齢確認は自己申告**のままです。公開前に本人確認の方法を決めること。
- **性別・住む場所の絞り込み**があるので、公開前に出会い系サイト規制法に当たらないか、地元警察署の生活安全課に相談すること。
- Supabase の無料プランは、しばらく使わないとプロジェクトが一時停止されることがあります（ダッシュボードから再開できます）。
- ゲストのログインは、同じネットワークから短時間にたくさん作ると制限がかかります。テストで何度も作り直すときは少し時間をあけてください。
