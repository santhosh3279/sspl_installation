<script setup>
// Panel login 2FA: an authenticator-app code after the password, on every
// address of the panel. The secret is saved only once a code has matched.
import { onMounted, ref } from 'vue'
import qrcode from 'qrcode-generator'
import { getJSON, postJSON } from '../api.js'
import { ask, toast } from '../ui.js'
const on = ref(null), enrol = ref(null), code = ref(''), busy = ref(false)
const load = async () => { try { on.value = (await getJSON('/api/2fa')).enabled } catch { on.value = null } }
onMounted(load)

function qr(text) {
  const q = qrcode(0, 'M')
  q.addData(text)
  q.make()
  return q.createDataURL(5, 4)
}

async function start() {
  const a = await ask('Turn on 2FA for the panel login?\n\nAfter the password, the panel then asks for a 6-digit code from an authenticator app (Google Authenticator, Microsoft Authenticator, 2FAS, Aegis…) on every address of the panel.\n\nIf the phone is lost, only root on this server can turn it off again (see the README).', { action: 'Continue', input: 'Panel admin password', password: true })
  if (!a) return
  busy.value = true
  try {
    const j = await postJSON('/api/2fa/start', { admin_password: a.value })
    if (j.error) { toast(j.error, 'error'); return }
    enrol.value = { ...j, img: qr(j.uri) }
    code.value = ''
  } catch { toast('The request failed.', 'error') } finally { busy.value = false }
}

async function confirm() {
  busy.value = true
  try {
    const j = await postJSON('/api/2fa/enable', { code: code.value })
    if (j.error) { toast(j.error, 'error'); return }
    enrol.value = null
    toast('2FA is on. The next sign-in asks for a code.', 'ok')
    await load()
  } catch { toast('The request failed.', 'error') } finally { busy.value = false }
}

async function off() {
  const a = await ask('Turn off 2FA for the panel login?\n\nSign-in then needs only the password again.', { action: 'Continue', danger: true, input: 'Panel admin password', password: true })
  if (!a) return
  const c = await ask('Current code\n\nThe 6-digit code your authenticator app shows now.', { action: 'Turn off 2FA', danger: true, input: 'Code' })
  if (!c) return
  try {
    const j = await postJSON('/api/2fa/disable', { admin_password: a.value, code: c.value })
    if (j.error) { toast(j.error, 'error'); return }
    toast('2FA is off.', 'ok')
    await load()
  } catch { toast('The request failed.', 'error') }
}
</script>
<template>
  <section class="panel"><div class="panel-top"><h2>Panel sign-in 2FA</h2><Badge v-if="on !== null" :kind="on ? 'ok' : 'warn'">{{ on ? 'on' : 'off' }}</Badge></div>
    <p class="hint">A code from an authenticator app after the password, on the panel's domain and on its IP address. Recommended once the panel has a public domain. The server's clock must be right (NTP).</p>
    <template v-if="enrol">
      <p class="hint">Scan this with the app, or type the key in by hand, then enter the code it shows.</p>
      <div class="inline" style="align-items:flex-start;gap:24px;margin:12px 0">
        <img :src="enrol.img" alt="QR code for the authenticator app" width="185" height="185" style="image-rendering:pixelated;background:#fff;border-radius:6px">
        <dl class="facts"><div><dt>Account</dt><dd>{{ enrol.account }}</dd></div><div><dt>Key</dt><dd><code style="word-break:break-all">{{ enrol.secret }}</code></dd></div></dl>
      </div>
      <form class="inline" @submit.prevent="confirm"><label class="field"><span>Code from the app</span><input v-model="code" inputmode="numeric" maxlength="7" autocomplete="one-time-code" required></label><button class="btn primary" :disabled="busy">Turn on 2FA</button><button type="button" class="btn" @click="enrol = null">Cancel</button></form>
    </template>
    <button v-else-if="on === false" class="btn" :disabled="busy" @click="start">Set up 2FA</button>
    <button v-else-if="on" class="btn danger" @click="off">Turn off 2FA</button>
  </section>
</template>
