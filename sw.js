// Service Worker: تثبيت التطبيق واستقبال الإشعارات حتى والتطبيق مغلق
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));

// لا نخزّن شيئاً مؤقتاً: كل طلب يذهب للشبكة كما هو
self.addEventListener('fetch', () => {});

self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) {}
  const body = data.body || 'StartNow';
  event.waitUntil(self.registration.showNotification('StartNow', {
    body,
    tag: data.tag || 'startnow',
    icon: 'icon-192.png',
    badge: 'icon-192.png',
    renotify: true,
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    if (all.length) return all[0].focus();
    return self.clients.openWindow('./');
  })());
});
