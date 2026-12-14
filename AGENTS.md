# hi! — 作業メモ（Claude・ChatGPT/Codex 共通）

- **このリポジトリ（hi-chat-app/hi）だけが正本**です。変更はすべてここに入れてください。
- main に push すると GitHub Pages（https://hi-chat-app.github.io/hi/）に自動で公開されます。
- iPhone アプリ（Capacitor）は、この index.html の Supabase 読み込みを `vendor/supabase.js` に差し替えて同梱しています。
- 画面を変えたら `sw.js` の VERSION を1つ上げてください（古い画面が残らないように）。
- データベースを変えたら `supabase.sql` にも同じ SQL を追記してください（何度実行しても壊れない形で）。
- `config.js` には公開してよいキー（publishable key）だけ。service_role / secret key は絶対に入れないこと。
- 文言は「短く、言い切る。余白を残す」トーン。「〜してね」「！」や絵文字は使わない。
