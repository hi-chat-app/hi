// hi! 話題の部屋。表示は既存のダイアログと同じ配色を使う。
(() => {
  const rooms = [
    ['daily', '日常'], ['music', '音楽'], ['games', 'ゲーム'],
    ['books', '読書'], ['food', '食べもの'], ['art', '創作']
  ];
  let active = '', version = 0;
  const node = (tag, text, cls) => {
    const n = document.createElement(tag);
    if (text) n.textContent = text;
    if (cls) n.className = cls;
    return n;
  };
  const button = (text, action) => {
    const b = node('button', text, 'pill'); b.type = 'button';
    b.onclick = action; return b;
  };
  const body = () => $('dlgBody');
  function roomList() {
    active = ''; version++;
    openD('話題の部屋', '<p>話したい話題を選びます。</p>', [['とじる', '', closeD]]);
    const list = node('div', '', 'room-list');
    for (const [key, name] of rooms) list.append(button(name, () => roomFeed(key, name)));
    body().append(list);
  }
  async function roomFeed(key, name) {
    active = key; const v = ++version;
    openD(name + 'の部屋', '<p>読み込み中…</p>', [['部屋一覧', '', roomList], ['とじる', '', closeD]]);
    const {data, error} = await sb.rpc('topic_read', {p_room: key});
    if (v !== version || !dlg.open || active !== key) return;
    const box = body(); box.replaceChildren();
    if (error) {
      box.append(node('p', '部屋を読み込めませんでした。'), button('再読み込み', () => roomFeed(key, name)));
      return;
    }
    const feed = node('div', '', 'room-feed');
    feed.setAttribute('aria-label', '部屋のメッセージ');
    if (!data.length) feed.append(node('p', 'まだ会話はありません。'));
    for (const m of data) {
      const card = node('article', '', 'room-card');
      const head = node('div', '', 'room-actions');
      head.append(node('b', m.name));
      if (m.user_id !== me) head.append(button('プロフィール', () => topicProfile(m, key, name)));
      card.append(head, node('p', m.body));
      if (m.user_id !== me) head.append(button('通報・ブロック', () => topicReport(m, key, name)));
      feed.append(card);
    }
    const form = node('form', '', 'room-form');
    const input = node('input'); input.maxLength = 500; input.required = true;
    input.placeholder = 'メッセージを入力'; input.setAttribute('aria-label', '部屋のメッセージ');
    const send = node('button', '送る', 'pill'); send.type = 'submit';
    const status = node('p', '', 'meta'); status.setAttribute('role', 'status');
    form.append(input, send);
    form.onsubmit = async e => {
      e.preventDefault(); const value = input.value.trim(); if (!value || send.disabled) return;
      send.disabled = true;
      const r = await sb.rpc('topic_send', {p_room: key, p_body: value});
      send.disabled = false;
      if (r.error) { status.textContent = '送信できませんでした。内容を確認して、時間をおいてお試しください。'; return; }
      if (v === version && dlg.open && active === key) await roomFeed(key, name);
    };
    box.append(feed, form, status, button('更新', () => roomFeed(key, name)));
    feed.scrollTop = feed.scrollHeight;
  }
  async function topicProfile(m, key, name) {
    const v = ++version;
    openD(m.name, '', [['もどる', '', () => roomFeed(key, name)]]);
    body().append(node('p', m.bio || '自己紹介はありません。'));
    const actions = node('div', '', 'room-actions'); body().append(actions);
    const r = await sb.rpc('is_friend', {other: m.user_id});
    if (v !== version || !dlg.open) return;
    if (r.error) { actions.append(node('p', '確認できませんでした。')); return; }
    if (r.data) {
      actions.append(button('個別チャット', () => {
        closeD(); openChat({id: m.user_id, name: m.name, color: m.color, avatar: m.avatar}, true, 'friends');
      }));
    } else {
      actions.append(button('♡ を送る・取り消す', async () => {
        const x = await sb.rpc('toggle_heart', {other: m.user_id});
        if (x.error) return toast('処理できませんでした');
        toast(x.data.mutual ? '友達になりました' : x.data.mine ? '♡ を送りました' : '♡ を取り消しました');
      }));
    }
  }
  function topicReport(m, key, name) {
    openD('通報・ブロック', '<p>運営にこの投稿を知らせます。ブロックすると相手の投稿も表示されなくなります。</p>', [
      ['通報する', 'danger', async () => {
        const r = await sb.rpc('topic_report', {p_message: m.id});
        if (r.error) return toast('通報できませんでした');
        toast('通報しました'); roomFeed(key, name);
      }],
      ['ブロックする', 'danger', async () => {
        const r = await sb.from('blocks').insert({blocker: me, blocked: m.user_id});
        if (r.error && r.error.code !== '23505') return toast('ブロックできませんでした');
        blockedIds.add(m.user_id); toast('ブロックしました'); roomFeed(key, name);
      }],
      ['もどる', '', () => roomFeed(key, name)]
    ]);
  }
  async function topicAdmin() {
    openD('部屋の通報', '<p>読み込み中…</p>', [['とじる', '', closeD]]);
    const r = await sb.rpc('topic_admin_reports');
    if (!dlg.open) return;
    body().replaceChildren();
    if (r.error) { body().append(node('p', '読み込めませんでした。')); return; }
    if (!r.data.length) body().append(node('p', '通報はありません。'));
    for (const m of r.data) {
      const card = node('article', '', 'room-card');
      card.append(node('b', m.name), node('p', m.room + '・' + m.body));
      card.append(button('投稿を削除', () => openD('投稿を削除', '<p>この投稿を削除します。元に戻せません。</p>', [
        ['削除する', 'danger', async () => {
          const x = await sb.rpc('topic_admin_delete', {p_message: m.message_id});
          if (x.error) return toast('削除できませんでした');
          toast('削除しました'); topicAdmin();
        }], ['もどる', '', topicAdmin]
      ])));
      body().append(card);
    }
  }
  const style = node('style');
  style.textContent = '.room-list,.room-feed,.room-form{display:flex;flex-direction:column;gap:10px}.room-feed{max-height:38vh;overflow:auto}.room-card{border:1px solid var(--line);border-radius:14px;padding:12px;overflow-wrap:anywhere}.room-card p{white-space:pre-wrap;margin:6px 0}.room-actions{display:flex;flex-wrap:wrap;align-items:center;gap:8px}.room-form input{font:inherit;color:var(--ink);background:var(--bg);border:1px solid var(--line);border-radius:12px;padding:12px}.room-form{margin:12px 0}';
  document.head.append(style);
  $('connectBtn').onclick = roomList;
  const admin = $('admTabVideo');
  if (admin) {
    const b = button('部屋の通報', topicAdmin);
    admin.parentElement.append(b);
  }
})();
