import { useEffect, useState } from 'react'
import { useNavigate, useSearchParams } from 'react-router-dom'
import {
  Globe, ShieldCheck, ShieldAlert, ArrowRight, ArrowLeft, Check,
  Loader2, PartyPopper,
} from 'lucide-react'
import { api } from '@/lib/api'
import { Field, ErrorNote } from '@/components/ui'

// --- types -----------------------------------------------------------------

interface SetupStatus {
  setup_completed: boolean
  hostname?: string
  has_users?: boolean
  token_valid?: boolean
}

// --- page ------------------------------------------------------------------

export function SetupPage() {
  const navigate = useNavigate()
  const [params] = useSearchParams()
  const token = params.get('token') ?? ''

  const [status, setStatus] = useState<SetupStatus | null>(null)
  const [step, setStep] = useState(0) // 0 welcome, 1 hostname, 2 admin, 3 done
  const [err, setErr] = useState('')
  const [busy, setBusy] = useState(false)
  const [httpsRequested, setHttpsRequested] = useState(false)

  // hostname step
  const [hostname, setHostname] = useState('')
  const [dns, setDns] = useState<'idle' | 'checking' | 'ok' | 'mismatch' | 'error' | 'ip'>('idle')
  const [dnsDetail, setDnsDetail] = useState<{ resolved?: string[]; note?: string; error?: string }>({})

  // admin step
  const [admin, setAdmin] = useState({ name: 'Admin', email: '', password: '' })

  useEffect(() => {
    api.get<SetupStatus>(`/v1/setup/status${token ? `?token=${encodeURIComponent(token)}` : ''}`)
      .then((r) => {
        setStatus(r)
        if (r.setup_completed) navigate('/login', { replace: true })
      })
      .catch(() => setStatus({ setup_completed: false }))
  }, [token, navigate]) // eslint-disable-line react-hooks/exhaustive-deps

  const checkDns = async () => {
    const h = hostname.trim().toLowerCase()
    if (!h) return
    setErr('')
    setDns('checking')
    try {
      const r = await api.post<{ matched: boolean; resolved?: string[]; note?: string; error?: string }>('/v1/setup/verify-hostname', { hostname: h })
      setDnsDetail(r)
      if (r.note) {
        setDns('ip')
      } else if (r.matched) {
        setDns('ok')
      } else if (r.error) {
        setDns('error')
      } else {
        setDns('mismatch')
      }
    } catch (ex: any) {
      setDns('error')
      setDnsDetail({ error: ex.message })
    }
  }

  const finishSetup = async () => {
    setErr('')
    if (!token) {
      setErr('Setup link is missing its token — open the exact link printed by the installer.')
      return
    }
    setBusy(true)
    try {
      const r = await api.post<{ https_requested?: boolean }>('/v1/setup', {
        token,
        hostname: hostname.trim().toLowerCase(),
        email: admin.email,
        password: admin.password,
        name: admin.name,
      })
      setHttpsRequested(!!r.https_requested)
      setStep(3)
    } catch (ex: any) {
      setErr(ex.message)
    } finally {
      setBusy(false)
    }
  }

  if (status === null) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-app p-4">
        <Loader2 className="animate-spin text-brand" size={28} />
      </div>
    )
  }

  const tokenKnown = status.has_users === false && token !== '' && status.token_valid === true
  // Show a warning (but let the user proceed) when the link has no token —
  // the installer always prints one; direct visits get instructions.
  const noToken = token === ''

  return (
    <div className="flex min-h-screen items-center justify-center bg-app p-4">
      <div className="w-full max-w-[560px] fade-up">
        <div className="mb-7 flex flex-col items-center gap-3 text-center">
          <div
            className="flex h-14 w-14 items-center justify-center rounded-[16px] text-white"
            style={{ background: 'linear-gradient(135deg, #2f73ff, #1646b9)', boxShadow: '0 8px 18px rgba(37,99,235,.27)' }}
          >
            <Globe size={28} strokeWidth={1.8} />
          </div>
          <div>
            <div className="text-[26px] font-bold tracking-[-.025em] text-ink">Welcome to EpicPanel</div>
            <p className="mx-auto mt-1 max-w-[380px] text-[12px] text-muted">
              {STEPS[step].subtitle}
            </p>
          </div>
        </div>

        <StepBar step={step} />

        <div className="card p-7">
          <ErrorNote message={err} />

          {noToken && step < 3 && (
            <div className="mb-5 rounded border border-[#ffe8b1] bg-warn-soft px-4 py-3 text-[13px] text-warn">
              <b>No setup token in this link.</b> For security, first-time setup requires the one-time link printed by the
              installer on your server. Run <code className="rounded bg-danger-soft px-1.5 py-0.5 font-mono text-[12px]">sudo epicpanel-api setup-token</code> and open the URL it prints.
            </div>
          )}

          {step === 0 && (
            <div className="space-y-5">
              <p className="text-[13.5px] leading-relaxed text-sub">
                Your server is prepared. The next steps will:
              </p>
              <ol className="space-y-2.5 text-[13.5px] text-ink">
                <li className="flex items-start gap-2.5"><Num n={1} /> Verify that your panel hostname points to this server — HTTPS is set up automatically.</li>
                <li className="flex items-start gap-2.5"><Num n={2} /> Create your administrator account with your secure one-time link.</li>
              </ol>
              <button className="btn-brand w-full justify-center py-2.5" onClick={() => setStep(1)}>
                Get Started <ArrowRight size={16} />
              </button>
            </div>
          )}

          {step === 1 && (
            <div className="space-y-5">
              <Field label="Panel hostname" hint="Where this panel will be reachable, e.g. panel.example.com. You can also leave it empty.">
                <div className="flex gap-2">
                  <input
                    className="input"
                    value={hostname}
                    onChange={(e) => { setHostname(e.target.value); setDns('idle') }}
                    placeholder="panel.example.com"
                  />
                  <button className="btn-primary shrink-0" onClick={checkDns} disabled={!hostname.trim() || dns === 'checking'}>
                    {dns === 'checking' ? <Loader2 size={15} className="animate-spin" /> : <ShieldCheck size={15} />} Check
                  </button>
                </div>
              </Field>
              {hostname.trim().toLowerCase().includes('.') && !/^\d+(\.\d+)*$/.test(hostname.trim()) && (
                <Note tone="ok"><ShieldCheck size={14} /> A free Let's Encrypt HTTPS certificate will be requested for this hostname automatically after setup.</Note>
              )}

              {dns === 'ip' && (
                <Note tone="ok"><ShieldCheck size={14} /> {dnsDetail.note}</Note>
              )}
              {dns === 'ok' && (
                <Note tone="ok"><ShieldCheck size={14} /> {hostname} points to this server ({dnsDetail.resolved?.join(', ')}) — verified.</Note>
              )}
              {dns === 'mismatch' && (
                <Note tone="warn">
                  <ShieldAlert size={14} /> {hostname} resolves to {dnsDetail.resolved?.join(', ')} which is not this server.
                  Add an A record pointing to this machine's IP, or continue anyway if you know it will be updated.
                </Note>
              )}
              {dns === 'error' && (
                <Note tone="warn"><ShieldAlert size={14} /> {dnsDetail.error ?? 'Could not resolve this hostname yet — DNS may need a few minutes to propagate.'}</Note>
              )}

              <div className="flex gap-2">
                <button className="btn-ghost flex-1 justify-center" onClick={() => setStep(0)}><ArrowLeft size={15} /> Back</button>
                <button className="btn-brand flex-1 justify-center" onClick={() => setStep(2)}>
                  {dns === 'mismatch' || dns === 'error' ? 'Continue Anyway' : 'Continue'} <ArrowRight size={16} />
                </button>
              </div>
            </div>
          )}

          {step === 2 && (
            <form onSubmit={(e) => { e.preventDefault(); void finishSetup() }} className="space-y-4">
              <Field label="Administrator name">
                <input className="input" value={admin.name} onChange={(e) => setAdmin({ ...admin, name: e.target.value })} placeholder="Admin" />
              </Field>
              <Field label="Admin email">
                <input className="input" type="email" required value={admin.email} onChange={(e) => setAdmin({ ...admin, email: e.target.value })} placeholder="admin@example.com" />
              </Field>
              <Field label="Admin password" hint="At least 10 characters — this account owns the whole panel.">
                <input className="input" type="password" required minLength={10} value={admin.password} onChange={(e) => setAdmin({ ...admin, password: e.target.value })} />
              </Field>
              <div className="flex gap-2">
                <button type="button" className="btn-ghost flex-1 justify-center" onClick={() => setStep(1)}><ArrowLeft size={15} /> Back</button>
                <button className="btn-brand flex-1 justify-center" disabled={busy || noToken}>
                  {busy ? 'Creating…' : 'Create Admin Account'}
                </button>
              </div>
            </form>
          )}

          {step === 3 && (
            <div className="space-y-5 text-center">
              <div className="flex justify-center"><PartyPopper size={36} className="text-brand" /></div>
              <div>
                <div className="text-[16px] font-extrabold text-ink">EpicPanel is ready.</div>
                <p className="mt-1 text-[13px] text-sub">Log in with the admin account you just created to start hosting.</p>
              </div>
              {httpsRequested && (
                <Note tone="ok">
                  <ShieldCheck size={14} />
                  <span>
                    Requesting a free Let's Encrypt certificate for <b>{hostname.trim().toLowerCase()}</b> in the
                    background. It is usually ready in under a minute — then open{' '}
                    <b>https://{hostname.trim().toLowerCase()}</b>. If not, open a terminal and run{' '}
                    <code className="font-mono">sudo epicpanel-https --domain {hostname.trim().toLowerCase()}</code>.
                  </span>
                </Note>
              )}
              <button className="btn-brand w-full justify-center py-2.5" onClick={() => navigate('/login', { replace: true })}>
                Go to Login <ArrowRight size={16} />
              </button>
            </div>
          )}
        </div>
      </div>
    </div>
  )
}

const STEPS = [
  { label: 'Welcome', subtitle: 'First-time setup — a few steps and your hosting control panel is live.' },
  { label: 'Hostname', subtitle: 'Point a hostname at this server and we will verify it.' },
  { label: 'Admin', subtitle: 'Create your administrator account.' },
  { label: 'Done', subtitle: 'Setup complete.' },
]

function StepBar({ step }: { step: number }) {
  return (
    <div className="mb-6 flex items-center justify-center gap-1.5">
      {STEPS.map((s, i) => (
        <div key={s.label} className="flex items-center gap-1.5">
          <div
            className={`flex h-7 items-center gap-1.5 rounded-full px-3 text-[11.5px] font-bold transition ${
              i === step ? 'bg-brand text-white' : i < step ? 'bg-brand/10 text-brand' : 'bg-surface-2 text-muted'
            }`}
          >
            {i < step ? <Check size={12} /> : <span>{i + 1}</span>}
            {s.label}
          </div>
          {i < STEPS.length - 1 && <div className={`h-0.5 w-4 rounded ${i < step ? 'bg-brand' : 'bg-line'}`} />}
        </div>
      ))}
    </div>
  )
}

function Num({ n }: { n: number }) {
  return <span className="mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-brand/10 text-[11px] font-black text-brand">{n}</span>
}

function Note({ tone, children }: { tone: 'ok' | 'warn'; children: React.ReactNode }) {
  const cls = tone === 'ok'
    ? 'border border-emerald-200 bg-emerald-50 text-emerald-800'
    : 'border border-[#ffe8b1] bg-warn-soft text-warn'
  return <div className={`flex items-start gap-2 rounded px-4 py-3 text-[13px] leading-relaxed ${cls}`}>{children}</div>
}
