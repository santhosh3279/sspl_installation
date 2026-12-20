// Entries for OpenWA's SSRF_ALLOWED_HOSTS. OpenWA compares each one exactly with a
// URL's hostname (lowercase, IPv6 without brackets): no scheme, port, path, CIDR or
// wildcard. The server (clean_ssrf_hosts in app.py) checks again before saving.

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/
// RFC 1123 labels; OpenWA also matches single-label names and underscores.
const HOSTNAME = /^(?=.{1,253}$)[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?(?:\.[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?)*$/

// Broad entries: allowed, but they open loopback or every address to webhooks and media.
const BROAD = new Set(['localhost', '0.0.0.0', '::', '::1'])
const isBroad = h => BROAD.has(h) || h.startsWith('127.') || h.endsWith('.localhost')

/** IPv6 as the URL parser prints it (compressed, lowercase), or null. */
function ipv6(h) {
  if (!h.includes(':')) return null
  try { return new URL(`http://[${h}]/`).hostname.slice(1, -1) } catch { return null }
}

/**
 * One typed entry to { host } or { error }; `notes` lists what was stripped,
 * `warn` is set for a broad entry.
 */
export function parseHost(raw) {
  let h = String(raw || '').trim().toLowerCase()
  const notes = []
  if (!h) return { error: 'empty' }
  if (h.includes('*')) return { error: `'${raw}': no wildcards. OpenWA matches each host exactly.` }
  const scheme = h.match(/^[a-z][a-z0-9+.-]*:\/\//)
  if (scheme) { h = h.slice(scheme[0].length); notes.push(`removed ${scheme[0]}`) }
  if (/^[^@/]*@/.test(h)) { h = h.replace(/^[^@/]*@/, ''); notes.push('removed the user name') }
  const slash = h.indexOf('/')
  if (slash >= 0) {
    // 10.0.0.0/24 typed on its own is a CIDR range, not a URL path.
    if (!scheme && /^[\d.:a-f[\]]+\/\d{1,3}$/.test(h)) {
      return { error: `'${raw}': no CIDR ranges. List each address on its own.` }
    }
    h = h.slice(0, slash); notes.push('removed the path')
  }
  h = h.replace(/[?#].*$/, '')
  if (h.startsWith('[')) {                            // [v6] or [v6]:port
    const m = h.match(/^\[([^\]]+)\](?::(\d+))?$/)
    if (!m) return { error: `'${raw}': not a valid IPv6 address` }
    if (m[2]) notes.push('removed the port')
    h = m[1]
  } else if (/^[^:]+:\d*$/.test(h)) {                 // host:port (one colon only)
    h = h.replace(/:\d*$/, ''); notes.push('removed the port')
  }
  h = h.replace(/\.$/, '')
  let host = null
  if (IPV4.test(h)) host = h
  else if (/^[\d.]+$/.test(h)) return { error: `'${raw}': not a valid IPv4 address (four numbers 0-255, for example 172.17.0.1)` }
  else if (h.includes(':')) {
    host = ipv6(h)
    if (!host) return { error: `'${raw}': not a valid IPv6 address` }
  } else if (HOSTNAME.test(h)) host = h
  else return { error: `'${raw}': not a hostname or IP address` }
  return { host, notes, warn: isBroad(host) ? `${host} is very broad: it lets webhooks and media URLs reach this machine's loopback or every address.` : '' }
}

/** Split typed or pasted text (commas, spaces, new lines) into entries. */
export const splitHosts = text => String(text || '').split(/[\s,;]+/).filter(Boolean)

export { isBroad }
