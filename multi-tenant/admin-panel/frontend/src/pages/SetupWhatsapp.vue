<script setup>
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import SetupFrame from '../components/SetupFrame.vue'
import { getJSON, postJSON } from '../api.js'
import { setup } from '../data.js'
import { job, onJobFinished, runAction } from '../useJob.js'
import { isBroad, parseHost, splitHosts } from '../ssrfHosts.js'
const key = ref(''), msg = ref(''), box = ref(null)
let timer
const url = (s, o) => 'http://' + (s.server_ip || location.hostname) + ':' + o.port
const install = o => runAction('install_openwa', {}, `Install OpenWA now?\n\nThis clones OpenWA, pulls its Docker image and starts it on port ${o.port}. A few minutes.`, { action: 'Install OpenWA' })
// Fetched on demand only, and hidden again so it is not left on screen.
async function show() {
  msg.value = 'Reading…'
  try {
    const j = await postJSON('/api/openwa/key', {})
    if (j.error) { msg.value = j.error; return }
    key.value = j.key; msg.value = ''
    clearTimeout(timer); timer = setTimeout(() => { key.value = '' }, 30000)
  } catch { msg.value = 'The request failed.' }
}
async function copy() {
  try { await navigator.clipboard.writeText(key.value) } catch { box.value.select(); document.execCommand('copy') }
  msg.value = 'Copied.'
}
onUnmounted(() => clearTimeout(timer))
// Extra SSRF_ALLOWED_HOSTS entries (this server's IP is always added by the
// installer): chips, saved as one comma-joined list. Seeded once from the saved list.
const chips = ref([]), draft = ref(''), notes = ref([]), result = ref(null), detected = ref(null)
let seeded = false
watch(() => setup.data?.components?.openwa, o => {
  if (!o?.installed || seeded) return
  chips.value = [...(o.ssrf_extra || [])]
  seeded = true
}, { immediate: true })
const ow = () => setup.data?.components?.openwa || {}
function addHosts(text) {
  const out = []
  for (const raw of splitHosts(text)) {
    const r = parseHost(raw)
    if (r.error) { out.push({ kind: 'crit', text: r.error }); continue }
    if (r.notes.length) out.push({ kind: 'warn', text: `${raw}: ${r.notes.join(', ')}. Saved as ${r.host}.` })
    if (r.host === ow().ssrf_server_ip) { out.push({ kind: '', text: `${r.host} is this server's IP, which is always allowed.` }); continue }
    if (chips.value.includes(r.host)) continue
    if (chips.value.length >= 20) { out.push({ kind: 'crit', text: 'At most 20 hosts.' }); break }
    chips.value.push(r.host)
  }
  notes.value = out
  return !out.some(n => n.kind === 'crit')
}
function onKey(e) {
  if (['Enter', ',', ' ', 'Tab'].includes(e.key) && draft.value.trim()) {
    e.preventDefault()
    if (addHosts(draft.value)) draft.value = ''
  } else if (e.key === 'Backspace' && !draft.value && chips.value.length) chips.value.pop()
}
const removeChip = h => { chips.value = chips.value.filter(x => x !== h) }
const broad = computed(() => chips.value.filter(isBroad))
// Does the running container have what was saved (this server + the extras)?
const matches = o => (o.ssrf_allowed || []).join(',') === (o.ssrf_expected || []).join(',')
async function detect() {
  detected.value = { loading: true, list: [] }
  try {
    const j = await getJSON('/api/openwa/ssrf-detect')
    detected.value = { list: j.candidates || [] }
  } catch { detected.value = { error: 'Could not detect. Try again.', list: [] } }
}
let offFinished
onMounted(() => {
  offFinished = onJobFinished(() => {
    if (result.value?.pending) result.value = { pending: false, rc: job.rc, finished: true }
  })
})
onUnmounted(() => offFinished?.())
async function saveHosts() {
  if (draft.value.trim() && !addHosts(draft.value)) return
  draft.value = ''
  const list = chips.value.join(',')
  const warn = broad.value.length ? `\n\nWarning: ${broad.value.join(', ')} ${broad.value.length > 1 ? 'are' : 'is'} very broad (loopback or every address).` : ''
  const ok = await runAction('openwa_ssrf', { ssrf_hosts: list },
    `Save the allowed hosts and restart OpenWA?\n\nAllowed after saving: ${[ow().ssrf_server_ip, ...chips.value].filter(Boolean).join(', ')}${warn}\n\nThe OpenWA container is recreated to load the new list. All linked WhatsApp sessions disconnect for up to a minute and then reconnect by themselves. The API key and the WhatsApp logins stay.`,
    { action: 'Save and restart' })
  if (ok) result.value = { pending: true }
}
</script>
<template>
  <SetupFrame title="WhatsApp API" lead="OpenWA sends WhatsApp messages for ERPNext.">
    <template #state="{ c }"><Badge :kind="c.openwa.installed ? 'ok' : 'warn'">{{ c.openwa.installed ? 'installed' : 'not installed' }}</Badge><Badge v-if="c.openwa.installed" :kind="c.openwa.running ? 'ok' : 'crit'">{{ c.openwa.running ? 'running' : 'stopped' }}</Badge></template>
    <template #default="{ s, c }">
      <section v-if="!c.openwa.installed" class="panel"><button v-if="s.scripts.openwa" class="btn primary" :disabled="job.active" @click="install(c.openwa)">Install OpenWA</button><p v-else class="hint">The OpenWA installer is not in the checkout.</p></section>
      <template v-else><section class="panel"><dl class="facts"><div><dt>Dashboard and API</dt><dd><a :href="url(s, c.openwa)" target="_blank" rel="noopener">{{ url(s, c.openwa) }}</a></dd></div><div><dt>API reference</dt><dd><a :href="url(s, c.openwa) + '/api/docs'" target="_blank" rel="noopener">Swagger</a></dd></div></dl></section>
        <section class="panel"><h2>API key</h2><p class="hint">Use it to sign in to the dashboard and as the <code>X-API-Key</code> header on API calls. It hides again after 30 seconds.</p><div class="inline"><input v-if="key" id="ow-key" ref="box" readonly :value="key" aria-label="API key"><button v-if="key" class="btn" @click="copy">Copy</button><button v-else class="btn" :disabled="!c.openwa.running" @click="show">Show API key</button><span class="hint" role="status">{{ msg }}</span></div></section>
        <form class="panel" @submit.prevent="saveHosts"><h2>SSRF Allowed Hosts</h2>
          <p class="hint">Hosts or IPs OpenWA may send webhooks to or fetch media from even though they are private addresses. Exact match only: no port, no http://, no CIDR. Example: 172.17.0.1</p>
          <p class="hint">This server's IP ({{ c.openwa.ssrf_server_ip }}) is always on the list, for ERPNext. The list also applies to media fetched by URL, so keep it short.</p>
          <dl class="facts"><div><dt>Effective in the container</dt><dd><code>SSRF_ALLOWED_HOSTS={{ (c.openwa.ssrf_allowed || []).join(',') }}</code>
            <Badge v-if="c.openwa.running && c.openwa.ssrf_managed" :kind="matches(c.openwa) ? 'ok' : 'warn'">{{ matches(c.openwa) ? 'matches the saved list' : 'differs from the saved list' }}</Badge></dd></div></dl>
          <p v-if="!c.openwa.ssrf_managed" class="notice">OpenWA runs from <code>{{ c.openwa.ssrf_dir || 'another folder' }}</code>, not <code>{{ c.openwa.ssrf_panel_dir }}</code>, so the panel cannot change its hosts. To manage it here, add <code>"openwa_dir": "{{ c.openwa.ssrf_dir || 'FOLDER' }}"</code> to <code>/opt/sspl-admin/config.json</code> and run <code>sudo systemctl restart sspl-admin</code>.</p>
          <template v-else>
            <div class="field"><span>Extra hosts</span>
              <div class="chips" @click="$refs.chipInput.focus()">
                <span v-for="h in chips" :key="h" class="badge" :class="{ warn: isBroad(h) }">{{ h }} <button type="button" class="chip-x" :aria-label="'Remove ' + h" @click.stop="removeChip(h)">×</button></span>
                <input id="ow-ssrf" ref="chipInput" class="chip-input" v-model="draft" placeholder="172.17.0.1 or erp.example.com, then Enter" autocomplete="off" aria-label="Add a host" @keydown="onKey" @blur="draft.trim() && addHosts(draft) && (draft = '')" @paste.prevent="addHosts($event.clipboardData.getData('text'))">
              </div>
            </div>
            <ul v-if="notes.length" class="ssrf-notes"><li v-for="(n, i) in notes" :key="i" class="hint" :class="n.kind && 'note-' + n.kind">{{ n.text }}</li></ul>
            <p v-for="h in broad" :key="'b' + h" class="notice">{{ h }} is very broad: webhooks and media URLs may then reach this machine's loopback or every address. Allowed, but only add it if you need it.</p>
            <div class="inline"><button class="btn primary" :disabled="job.active">Save and restart OpenWA</button><button type="button" class="btn" @click="detect">Detect ERPNext host</button></div>
            <div v-if="detected" class="ssrf-detect">
              <p v-if="detected.loading" class="hint">Detecting…</p><p v-if="detected.error" class="hint note-crit">{{ detected.error }}</p>
              <div v-for="d in detected.list" :key="d.host" class="inline"><code>{{ d.host }}</code><span class="hint">{{ d.label }}</span>
                <button v-if="!d.always" type="button" class="btn small" :disabled="chips.includes(d.host)" @click="addHosts(d.host)">{{ chips.includes(d.host) ? 'Added' : 'Add' }}</button></div>
              <p v-if="detected.list.length" class="hint">Add the address used in ERPNext's "ERPNext URL for OpenWA". If it is this server's IP, nothing needs adding.</p>
            </div>
            <p v-if="result" class="notice" :class="result.pending ? '' : (result.rc === 0 && matches(c.openwa) ? 'ok' : 'crit')" role="status">
              <template v-if="result.pending">Saving and restarting OpenWA… The terminal shows the progress.</template>
              <template v-else-if="result.rc === 0">Saved ✓ · Restarted ✓ · Effective value {{ matches(c.openwa) ? 'matches ✓' : 'does not match yet. Reload in a moment.' }}</template>
              <template v-else>The update failed (exit {{ result.rc }}). Open the terminal for details.</template>
            </p>
          </template></form></template>
    </template>
  </SetupFrame>
</template>
<style scoped>
.chips { display:flex; flex-wrap:wrap; gap:6px; align-items:center; padding:6px 8px; border:1px solid var(--line); border-radius:var(--r); background:var(--surface); cursor:text }
.chips .badge { display:inline-flex; align-items:center; gap:4px; font-size:13.5px; padding:2px 4px 2px 10px }
.chips input.chip-input { flex:1 1 220px; width:auto; border:0; outline:0; background:transparent; padding:4px; min-width:160px }
.chip-x { border:0; background:transparent; color:inherit; cursor:pointer; font-size:15px; line-height:1; padding:0 4px; border-radius:10px }
.chip-x:hover, .chip-x:focus-visible { background:var(--ground) }
.ssrf-notes { list-style:none; padding:0; margin:0 }
.note-warn { color:var(--warn) } .note-crit { color:var(--crit) }
.ssrf-detect { display:grid; gap:6px }
</style>
