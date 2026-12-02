// ============================================================
// دالة إدارة الحسابات — تُستخدم فقط من لوحة المسؤول.
// تتحقق أولاً أن المتصل مسؤول نشط، ثم تنفّذ العملية بمفتاح الخدمة
// الذي لا يصل إطلاقاً إلى المتصفح.
// ============================================================
import { createClient } from 'npm:@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (obj: unknown, status = 200) =>
  new Response(JSON.stringify(obj), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

const USERNAME_RE = /^[a-z0-9_.-]{3,30}$/;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });

  try {
    const url = Deno.env.get('SUPABASE_URL') ?? '';
    // أسماء المفاتيح تختلف بين المشاريع القديمة والجديدة، لذلك نقرأ الاسمين
    const anon = Deno.env.get('SUPABASE_ANON_KEY') ?? Deno.env.get('SUPABASE_PUBLISHABLE_KEY') ?? '';
    const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? Deno.env.get('SUPABASE_SECRET_KEY') ?? '';
    if (!url || !anon || !service) {
      return json({ error: 'إعدادات الخادم ناقصة: مفاتيح الدالة غير موجودة' }, 500);
    }

    // 1) من المتصل؟ نستخدم توكن المستخدم نفسه
    const userClient = createClient(url, anon, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: { user } } = await userClient.auth.getUser();
    if (!user) return json({ error: 'غير مسجّل الدخول' }, 401);

    // 2) هل هو مسؤول نشط؟
    const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: me } = await admin.from('profiles').select('role, disabled').eq('id', user.id).single();
    if (!me || me.role !== 'admin' || me.disabled) return json({ error: 'هذه العملية للمسؤول فقط' }, 403);

    const body = await req.json();

    switch (body.action) {
      case 'list_users': {
        const { data, error } = await admin.from('profiles')
          .select('id, username, display_name, role, disabled, created_at')
          .order('created_at');
        if (error) throw error;
        return json({ users: data });
      }

      case 'create_user': {
        const username = String(body.username ?? '').trim().toLowerCase();
        const displayName = String(body.display_name ?? '').trim();
        const password = String(body.password ?? '');
        const role = body.role === 'admin' ? 'admin' : 'user';
        if (!USERNAME_RE.test(username)) return json({ error: 'اسم المستخدم: إنجليزي صغير وأرقام و _ . - (3 إلى 30 حرفاً)' }, 400);
        if (!displayName || displayName.length > 60) return json({ error: 'الاسم المعروض مطلوب (60 حرفاً كحد أقصى)' }, 400);
        if (password.length < 8) return json({ error: 'كلمة المرور 8 أحرف على الأقل' }, 400);

        const { data: created, error: e1 } = await admin.auth.admin.createUser({
          email: `${username}@startnow.app`,
          password,
          email_confirm: true,
        });
        if (e1 || !created.user) return json({ error: 'تعذّر إنشاء الحساب، ربما الاسم مستخدم من قبل' }, 400);

        const { error: e2 } = await admin.from('profiles').insert({
          id: created.user.id, username, display_name: displayName, role,
        });
        if (e2) {
          await admin.auth.admin.deleteUser(created.user.id); // تراجع كامل عند الفشل
          return json({ error: 'اسم المستخدم مستخدم من قبل' }, 400);
        }
        return json({ id: created.user.id });
      }

      case 'update_user': {
        const id = String(body.id ?? '');
        if (!id) return json({ error: 'المعرّف مطلوب' }, 400);
        if (id === user.id && body.disabled === true) return json({ error: 'لا يمكنك تعطيل حسابك أنت' }, 400);

        if (typeof body.display_name === 'string') {
          const dn = body.display_name.trim();
          if (!dn || dn.length > 60) return json({ error: 'الاسم غير صالح' }, 400);
          const { error } = await admin.from('profiles').update({ display_name: dn }).eq('id', id);
          if (error) throw error;
        }
        if (typeof body.password === 'string' && body.password !== '') {
          if (body.password.length < 8) return json({ error: 'كلمة المرور 8 أحرف على الأقل' }, 400);
          const { error } = await admin.auth.admin.updateUserById(id, { password: body.password });
          if (error) throw error;
        }
        if (typeof body.disabled === 'boolean') {
          // تعطيل فعلي: يمنع تسجيل الدخول (ban) ونُحدّث الملف أيضاً
          const { error: e1 } = await admin.auth.admin.updateUserById(id, {
            ban_duration: body.disabled ? '876000h' : 'none',
          });
          if (e1) throw e1;
          const { error: e2 } = await admin.from('profiles').update({ disabled: body.disabled }).eq('id', id);
          if (e2) throw e2;
        }
        return json({});
      }

      default:
        return json({ error: 'إجراء غير معروف' }, 400);
    }
  } catch (e) {
    return json({ error: 'خطأ في الخادم: ' + String((e as Error).message ?? e) }, 500);
  }
});
