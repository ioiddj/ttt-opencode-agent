import fs from 'node:fs'
import path from 'node:path'

const TARGET = process.env.OPENCODE_URL || 'http://127.0.0.1:4096/api'
const PASS = process.env.OPENCODE_SERVER_PASSWORD || ''
const USER = process.env.OPENCODE_SERVER_USERNAME || 'opencode'
const OUT = process.env.OC_STATE_FILE || '/home/user/.config/ttt/plugins/opencode-chat/state.json'
const REQ = process.env.OC_REQ_FILE || '/home/user/.config/ttt/plugins/opencode-chat/req.json'
const POLL = Number(process.env.OC_POLL_MS || 1500)
const LOCK = process.env.OC_SYNC_LOCK || (OUT + '.lock')

// simple singleton lock to avoid duplicate writers regrowing state.json
try {
  fs.mkdirSync(path.dirname(LOCK), { recursive: true })
  const lockBody = JSON.stringify({ pid: process.pid, started: Date.now(), out: OUT })
  try {
    fs.writeFileSync(LOCK, lockBody, { flag: 'wx' })
  } catch (e) {
    if (e && e.code === 'EEXIST') {
      let old = null
      try { old = JSON.parse(fs.readFileSync(LOCK, 'utf8')) } catch { old = null }
      if (old && old.pid && old.pid !== process.pid) {
        try {
          process.kill(old.pid, 0)
          console.error('oc-sync already running pid=' + old.pid)
          process.exit(0)
        } catch (e2) {
          if (e2 && e2.code === 'EPERM') { console.error('oc-sync lock held by pid=' + old.pid + ' (EPERM)'); process.exit(0) }
          // stale lock
        }
      }
      try { fs.unlinkSync(LOCK) } catch {}
      try {
        fs.writeFileSync(LOCK, lockBody, { flag: 'wx' })
      } catch (e3) {
        if (e3 && e3.code === 'EEXIST') { console.error('oc-sync lock race, exiting'); process.exit(0) }
        throw e3
      }
    } else {
      throw e
    }
  }
  process.on('exit', () => { try { const cur = JSON.parse(fs.readFileSync(LOCK,'utf8')); if (cur && cur.pid === process.pid) fs.unlinkSync(LOCK) } catch {} })
} catch {}

const headers = { 'Accept': 'application/json', 'Content-Type': 'application/json' }
if (PASS) headers['Authorization'] = 'Basic ' + Buffer.from(USER + ':' + PASS).toString('base64')

async function api(method, p, body) {
  const r = await fetch(TARGET + p, { method, headers, body: body ? JSON.stringify(body) : undefined })
  const t = await r.text()
  try { const j = JSON.parse(t); return j.data !== undefined && j.error === undefined ? j.data : j } catch { return t }
}

function trunc(s, n) {
  if (typeof s !== 'string') return s
  return s.length > n ? s.slice(0, n) + '…' : s
}

function compactPart(p) {
  if (!p || typeof p !== 'object') return p
  const out = { type: p.type }
  if (p.id) out.id = p.id
  if (p.tool) out.tool = p.tool
  if (p.name) out.name = p.name
  if (p.agent) out.agent = p.agent
  if (p.description) out.description = trunc(p.description, 200)
  if (p.prompt) out.prompt = trunc(p.prompt, 300)
  if (typeof p.text === 'string') out.text = trunc(p.text, 2000)
  if (p.filename) out.filename = p.filename
  if (p.url) out.url = p.url
  if (p.mime) out.mime = p.mime
  if (p.reason) out.reason = p.reason
  if (Array.isArray(p.files)) out.files = p.files.slice(0, 20)
  if (p.synthetic) out.synthetic = p.synthetic
  if (p.state && typeof p.state === 'object') {
    const st = p.state
    const inp = st.input && typeof st.input === 'object' ? st.input : {}
    out.state = {
      status: st.status,
      title: trunc(st.title, 200),
      output: trunc(typeof st.output === 'string' ? st.output : '', 800),
      error: trunc(typeof st.error === 'string' ? st.error : (st.error && st.error.message) || '', 300),
      input: {
        command: trunc(inp.command, 300),
        filePath: inp.filePath,
        path: inp.path,
        description: trunc(inp.description, 200),
        pattern: inp.pattern,
        url: inp.url,
        query: inp.query,
      },
      metadata: st.metadata && typeof st.metadata === 'object' ? { exit: st.metadata.exit } : undefined,
    }
  }
  return out
}

function compactMessages(msgs) {
  if (!Array.isArray(msgs)) return msgs
  const tail = msgs.slice(-60)
  return tail.map(m => {
    if (!m || typeof m !== 'object') return m
    const info = m.info && typeof m.info === 'object' ? m.info : {}
    return {
      info: { id: info.id, role: info.role, agent: info.agent, modelID: info.modelID, providerID: info.providerID, error: info.error },
      parts: Array.isArray(m.parts) ? m.parts.slice(-80).map(compactPart) : [],
    }
  })
}

let lastGood = { sessions: [], statuses: {}, messages: {}, providers: [], defaults: {}, skills: [], commands: [] }
let lastPayload = ''
try {
  if (fs.existsSync(OUT)) {
    const prev = JSON.parse(fs.readFileSync(OUT, 'utf8'))
    if (prev && typeof prev === 'object') lastGood = { ...lastGood, sessions: prev.sessions || [], statuses: prev.statuses || {}, messages: prev.messages || {}, providers: prev.providers || [], defaults: prev.defaults || {}, skills: prev.skills || [], commands: prev.commands || [] }
  }
} catch {}

function capSessions(sessions) {
  if (!Array.isArray(sessions)) return []
  // Keep recent 50 sessions with minimal fields to bound state size.
  return sessions.slice(0, 50).map(s => {
    if (!s || typeof s !== 'object') return s
    return { id: s.id, title: trunc(s.title, 200), slug: s.slug, parentID: s.parentID, time: s.time }
  })
}

async function tick() {
  const state = { ok: true, time: Date.now(), ...lastGood }
  try {
    const sessions = await api('GET', '/session?roots=true')
    if (Array.isArray(sessions)) state.sessions = capSessions(sessions)
    const statuses = await api('GET', '/session/status')
    if (statuses && typeof statuses === 'object' && !Array.isArray(statuses)) state.statuses = statuses
    const prov = await api('GET', '/config/providers')
    if (prov && typeof prov === 'object') {
      if (Array.isArray(prov.providers)) state.providers = prov.providers.slice(0, 100)
      if (prov.default && typeof prov.default === 'object') state.defaults = prov.default
    }
    const skills = await api('GET', '/app/skills')
    if (Array.isArray(skills)) state.skills = skills.slice(0, 200)
    const commands = await api('GET', '/command')
    if (Array.isArray(commands)) state.commands = commands.slice(0, 200)
    const list = Array.isArray(state.sessions) ? state.sessions.slice(0, 10) : []
    const msgs = {}
    for (const s of list) {
      if (s && s.id) {
        try { const m = await api('GET', `/session/${encodeURIComponent(s.id)}/message?limit=120`); if (Array.isArray(m)) msgs[s.id] = compactMessages(m) } catch { if (lastGood.messages && lastGood.messages[s.id]) msgs[s.id] = lastGood.messages[s.id] }
      }
    }
    // keep previous messages for sessions no longer in top list (small cache)
    if (lastGood.messages) {
      for (const k of Object.keys(lastGood.messages)) { if (!msgs[k]) msgs[k] = lastGood.messages[k] }
      const keys = Object.keys(msgs)
      if (keys.length > 15) { for (const k of keys.slice(0, keys.length - 15)) delete msgs[k] }
    }
    state.messages = msgs
    lastGood = { sessions: state.sessions, statuses: state.statuses, messages: state.messages, providers: state.providers, defaults: state.defaults, skills: state.skills, commands: state.commands }
  } catch (e) {
    state.ok = false
    state.error = String(e)
  }

  try {
    if (fs.existsSync(REQ)) {
      // Claim file by rename so a concurrent writer creates a fresh req.json instead of being unlinked/lost.
      const claim = REQ + '.processing'
      let raw = ''
      let keepClaim = false
      try {
        fs.renameSync(REQ, claim)
        raw = fs.readFileSync(claim, 'utf8')
        if (raw) {
          let req
          try { req = JSON.parse(raw) } catch { req = null; state.reqError = 'req parse failed (dropped)' }
          if (req && typeof req === 'object') {
            const status = req.status || 'queued'
            const ageMs = req.ts ? (Date.now() - (Number(req.ts) * 1000)) : 0
            // If direct transport marked in-flight/done recently, skip to avoid duplicate send.
            // Put inflight-fresh claim back so the sender can mark done/queued (prevents lost req on send failure).
            if ((status === 'inflight' || status === 'done') && ageMs >= 0 && ageMs < 120000) {
              if (status === 'inflight') {
                try {
                  if (!fs.existsSync(REQ)) { fs.renameSync(claim, REQ); keepClaim = true }
                } catch {}
              }
              // done (or inflight but a newer req exists): drop claimed copy
            } else if (status === 'queued' || status === 'inflight' || !req.status) {
              if (req.type === 'create_session') {
                await api('POST', '/session', { title: req.title || 'New chat' })
              } else if (req.type === 'prompt' && req.sessionID) {
                await api('POST', `/session/${encodeURIComponent(req.sessionID)}/prompt_async`, req.body || {})
              } else if (req.type === 'http_post' && typeof req.path === 'string') {
                await api('POST', req.path, req.body || {})
              }
            }
          }
        }
      } finally {
        // no-unsafe-deletion: only remove the claimed copy we own
        if (!keepClaim) { try { if (fs.existsSync(claim)) fs.unlinkSync(claim) } catch {} }
      }
    }
  } catch (e) {
    // ENOENT from race between exists/read/rename is benign; surface others.
    if (!(e && e.code === 'ENOENT')) state.reqError = String(e)
  }

  const payload = JSON.stringify({ ok: state.ok, error: state.error || null, reqError: state.reqError || null, sessions: state.sessions, statuses: state.statuses, messages: state.messages, providers: state.providers, defaults: state.defaults, skills: state.skills, commands: state.commands })
  if (payload === lastPayload) return
  fs.mkdirSync(path.dirname(OUT), { recursive: true })
  const tmp = OUT + '.tmp'
  const MAX_STATE_BYTES = 2 * 1024 * 1024
  let body = JSON.stringify(state)
  if (body.length > MAX_STATE_BYTES) {
    // Trim largest caches first; keep sessions/statuses so UI stays usable.
    const slim = { ...state, messages: {}, providers: [], skills: [], commands: [] }
    slim.reqError = (slim.reqError ? slim.reqError + '; ' : '') + 'state compacted to fit 2MB cap'
    body = JSON.stringify(slim)
    if (body.length > MAX_STATE_BYTES) {
      slim.sessions = (Array.isArray(state.sessions) ? state.sessions.slice(0, 20) : [])
      slim.statuses = {}
      body = JSON.stringify(slim)
    }
    if (body.length > MAX_STATE_BYTES) {
      slim.sessions = []
      body = JSON.stringify(slim)
    }
    state.reqError = slim.reqError
  }
  lastPayload = payload
  fs.writeFileSync(tmp, body)
  fs.renameSync(tmp, OUT)
  try { fs.appendFileSync(OUT + '.write.log', JSON.stringify({t:new Date().toISOString(),pid:process.pid,script:process.argv[1]||'',bytes:body.length,sessions:(state.sessions||[]).length}) + '\n') } catch {}
}

await tick()
setInterval(() => { tick().catch(e => { try { const prev = fs.existsSync(OUT) ? JSON.parse(fs.readFileSync(OUT, 'utf8')) : {}; const tmp = OUT + '.tmp'; fs.writeFileSync(tmp, JSON.stringify({ ...prev, ok: false, error: String(e), time: Date.now() })); fs.renameSync(tmp, OUT) } catch {} }) }, POLL)
console.log('oc-sync -> ' + OUT)
