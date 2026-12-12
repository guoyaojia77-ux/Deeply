/// <reference path="../sdk/deeply.d.ts" />

var HOME_PAGE_ID = 'home-guardian.home';

async function syncNav() {
  var cfg = (await deeply.settings.get()) || {};
  var items = [
    { pageId: HOME_PAGE_ID, label: '主页', icon: 'person' },
    { pageId: 'characters', label: '卡片', icon: 'gift' },
  ];
  if (cfg.showImagesTab !== false) {
    items.push({ pageId: 'images', label: '图片', icon: 'image' });
  }
  await deeply.shell.setNav({
    type: 'capsule',
    showDrawerButton: true,
    drawerIcon: 'drag',
    items: items,
  });
}

async function pickCharacter(cfg) {
  var list = (await deeply.data.characters.list()) || [];
  var wanted = cfg && typeof cfg.characterId === 'string' ? cfg.characterId.trim() : '';
  if (wanted) {
    for (var i = 0; i < list.length; i++) {
      if (list[i].id === wanted) return list[i];
    }
  }
  for (var j = 0; j < list.length; j++) {
    if (!list[j].builtin) return list[j];
  }
  return list.length > 0 ? list[0] : null;
}

deeply.pages.register({
  id: HOME_PAGE_ID,
  title: '主页',
  icon: 'person',
  order: -10,
  render: async function () {
    var cfg = (await deeply.settings.get()) || {};
    var ch = await pickCharacter(cfg);
    var charId = ch ? ch.id : null;
    var charName = ch && ch.name ? ch.name : '顾守';
    var greeting = cfg.greeting && String(cfg.greeting).trim()
      ? String(cfg.greeting).trim()
      : '主人，你来了。';
    var fixedTime = cfg.fixedTime && String(cfg.fixedTime).trim()
      ? String(cfg.fixedTime).trim()
      : null;

    var stats = charId
      ? await deeply.data.chats.stats({ characterId: charId })
      : null;
    if (!stats || !stats.daysTogether) {
      stats = await deeply.data.chats.stats({});
    }
    var days = stats && stats.daysTogether > 0 ? stats.daysTogether : 1;

    var clockPropsDate = {
      format: 'date',
      size: 14,
      weight: '500',
      color: '#344054',
      align: 'center',
      shadow: true,
    };
    var clockPropsTime = {
      format: 'HH:mm',
      size: 72,
      weight: '700',
      color: '#3A404A',
      align: 'center',
      letterSpacing: 1.5,
      height: 1.04,
      shadow: true,
    };
    if (fixedTime) {
      clockPropsDate.fixedTime = fixedTime;
      clockPropsTime.fixedTime = fixedTime;
    }

    var avatarProps = {
      src: 'assets/avatar.svg',
      name: charName,
      size: 86,
      shape: 'circle',
      ring: 'glass',
      ringWidth: 11,
    };
    if (charId) avatarProps.characterId = charId;

    return {
      type: 'page',
      props: {
        safeArea: { top: true, bottom: true, left: true, right: true },
      },
      children: [
        {
          type: 'background',
          props: {
            source: 'wallpaper',
            fallbackSrc: 'assets/wallpaper.svg',
            gradient: {
              begin: 'topCenter',
              end: 'bottomCenter',
              colors: ['#14FFFFFF', '#08FFFFFF', '#26DCE6F2'],
            },
          },
        },
        {
          id: 'settings-entry',
          type: 'glass',
          props: {
            top: 8,
            right: 16,
            shape: 'circle',
            width: 44,
            height: 44,
            control: 'header',
            color: '#66FFFFFF',
            border: '#B8FFFFFF',
          },
          children: [
            {
              type: 'iconButton',
              props: {
                icon: 'settings',
                tooltip: '设置',
                size: 42,
                iconSize: 21,
                color: '#2B323D',
              },
              on: { tap: 'open.settings' },
            },
          ],
        },
        {
          type: 'column',
          props: {
            align: 'center',
            justify: 'center',
            top: 56,
            left: 24,
            right: 24,
            bottom: 92,
          },
          children: [
            { type: 'clock', props: clockPropsDate },
            { type: 'spacer', props: { size: 4 } },
            { type: 'clock', props: clockPropsTime },
            { type: 'spacer', props: { size: 28 } },
            { type: 'avatar', props: avatarProps },
            { type: 'spacer', props: { size: 16 } },
            {
              type: 'text',
              props: {
                text: charName,
                size: 24,
                weight: '600',
                color: '#1D2430',
                align: 'center',
                shadow: true,
              },
            },
            { type: 'spacer', props: { size: 4 } },
            {
              type: 'text',
              props: {
                text: '第 ' + days + ' 天',
                size: 13,
                weight: '500',
                color: '#475467',
                align: 'center',
                shadow: true,
              },
            },
            { type: 'spacer', props: { size: 10 } },
            {
              type: 'text',
              props: {
                text: greeting,
                size: 17,
                weight: '500',
                color: '#2B323D',
                align: 'center',
                shadow: true,
              },
            },
            { type: 'spacer', props: { size: 40 } },
            {
              type: 'row',
              props: {
                gap: 36,
                justify: 'center',
                align: 'center',
              },
              children: [
                {
                  id: 'btn-memory',
                  type: 'button',
                  props: {
                    layout: 'vertical',
                    icon: 'book',
                    label: '记忆',
                    iconSize: 23,
                    color: '#2B323D',
                    data: charId ? { scope: 'character:' + charId } : {},
                  },
                  on: { tap: 'open.memory' },
                },
                {
                  id: 'btn-chats',
                  type: 'button',
                  props: {
                    layout: 'vertical',
                    icon: 'list',
                    label: '对话',
                    iconSize: 23,
                    color: '#2B323D',
                  },
                  on: { tap: 'open.drawer' },
                },
                {
                  id: 'btn-chat',
                  type: 'button',
                  props: {
                    layout: 'vertical',
                    icon: 'chat',
                    label: '聊天',
                    iconSize: 23,
                    color: '#2B323D',
                    data: charId ? { characterId: charId } : {},
                  },
                  on: { tap: 'open.chat' },
                },
              ],
            },
          ],
        },
      ],
    };
  },
});

deeply.shell.setHome(HOME_PAGE_ID);
syncNav();

deeply.on('settings.changed', async function () {
  await syncNav();
  await deeply.pages.refresh(HOME_PAGE_ID);
});
deeply.on('chat.created', function () {
  deeply.pages.refresh(HOME_PAGE_ID);
});
deeply.on('chat.deleted', function () {
  deeply.pages.refresh(HOME_PAGE_ID);
});
deeply.on('message.added', function () {
  deeply.pages.refresh(HOME_PAGE_ID);
});
