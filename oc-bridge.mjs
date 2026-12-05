import http from 'node:http'
import fs from 'node:fs'

const TARGET = process.env.OPENCODE_URL || 'http://127.0.0.1:4096/api'
const PASS = process.env.OPENCODE_SERVER_PASSWORD || ''
const USER = process.env.OPENCODE_SERVER_USERNAME || 'opencode'
const PORT = Number(process.env.OC_BRIDGE_PORT || 4097)
const STATE_FILE = process.env.OC_STATE_FILE || new URL('./state.json', import.meta.url).pathname

const server = http.createServer(async (req, res) => {
  try {
  const u = new URL(req.url, 'http://127.0.0.1')
  res.setHeader('Access-Control-Allow-Origin', '*')
  res.setHeader('Access-Control-Allow-Methods', 'GET,POST,OPTIONS')
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type,Authorization')
  res.setHeader('Content-Type', 'application/json')
  if (req.method === 'OPTIONS') {
    res.statusCode = 204
    res.end()
    return
  }
  if (u.pathname === '/health') {
    res.end(JSON.stringify({ ok: true }))
    return
  }
  if (u.pathname === '/state') {
    try {
      const reqPath = u.searchParams.get('path')
      const allowed = [STATE_FILE, new URL('./state.json', import.meta.url).pathname, '/tmp/opencode/oc-test-state.json']
      const file = (reqPath && allowed.includes(reqPath)) ? reqPath : STATE_FILE
      const st = fs.statSync(file)
      const max = 2 * 1024 * 1024
      if (st.size > max) {
        res.statusCode = 413
        res.end(JSON.stringify({ ok: false, error: 'state too large', bytes: st.size, max }))
        return
      }
      const body = fs.readFileSync(file, 'utf8')
      res.end(body)
    } catch (e) {
      res.statusCode = 404
      res.end(JSON.stringify({ ok: false, error: String(e), path: STATE_FILE }))
    }
    return
  }
  if (u.pathname === '/proxy') {
    const method = (u.searchParams.get('method') || 'GET').toUpperCase()
    const path = u.searchParams.get('path') || '/session'
    let body = ''
    if (method !== 'GET' && method !== 'HEAD') {
      const maxBody = 256 * 1024
      body = await new Promise((resolve, reject) => {
        let b = ''
        let done = false
        req.on('data', (c) => {
          if (done) return
          b += c
          if (b.length > maxBody) { done = true; reject(new Error('request body too large')); try { req.destroy() } catch {} }
        })
        req.on('end', () => { if (!done) resolve(b) })
        req.on('error', (e) => { if (!done) { done = true; reject(e) } })
      }).catch((e) => { throw e })
      if (!body) body = u.searchParams.get('body') || ''
      if (body.length > maxBody) {
        res.statusCode = 413
        res.end(JSON.stringify({ error: 'request body too large' }))
        return
      }
    }
    const headers = { 'Accept': 'application/json', 'Content-Type': 'application/json' }
    if (PASS) headers['Authorization'] = 'Basic ' + Buffer.from(USER + ':' + PASS).toString('base64')
    try {
      const r = await fetch(TARGET + path, { method, headers, body: (method === 'GET' || method === 'HEAD') ? undefined : (body || '{}') })
      const text = await r.text()
      res.statusCode = r.status
      res.end(text)
    } catch (e) {
      res.statusCode = 502
      res.end(JSON.stringify({ error: String(e) }))
    }
    return
  }
  res.statusCode = 404
  res.end(JSON.stringify({ error: 'not found' }))
  } catch (e) {
    if (!res.headersSent) res.statusCode = 500
    try { res.end(JSON.stringify({ error: String(e) })) } catch {}
  }
})

server.listen(PORT, '127.0.0.1', () => console.log('oc-bridge on ' + PORT + ' -> ' + TARGET))
