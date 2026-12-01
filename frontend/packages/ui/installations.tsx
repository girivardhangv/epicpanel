import {
  createContext, useCallback, useContext, useEffect, useMemo, useRef, useState,
} from 'react'
import type { ReactNode } from 'react'
import {
  AlertTriangle, Check, CheckCircle2, ChevronRight, ChevronUp, Clock, Copy,
  ListChecks, Loader2, Package, RotateCw, Server as ServerIcon, Timer, XCircle,
} from 'lucide-react'
import { ErrorNote, Field, Modal, Select } from '@epicpanel/forms'
import { pushToast } from './kit'

export type InstallJobStatus = 'pending' | 'running' | 'success' | 'failed'

export interface InstallJob {
  id: string
  server_id: string
  type: string
  status: InstallJobStatus
  progress: number
  progress_step?: string
  error?: string
  payload?: {
    type?: string
    version?: string
    name?: string
    runtime_id?: string
  }
  attempts?: number
  max_attempts?: number
  claimed_at?: string | null
  created_at: string
  updated_at?: string
  finished_at?: string | null
}

export interface InstallServerRef {
  id: string
  name: string
  hostname?: string
  status?: string
  organization_id?: string
}

export interface InstallationRuntime extends InstallRuntimeRef {
  id: string
  status: string
  error_message?: string
}

export interface InstallRuntimeRef {
  server_id: string
  type: string
  version: string
}

export interface InstallCatalogItem {
  type: string
  label?: string
  versions: string[]
  defaultVersion?: string
  description?: string
}

export interface InstallChoice {
  serverId: string
  type: string
  version: string
}

export const INSTALL_ENGINE_META: Record<string, { label: string; description: string }> = {
  php: { label: 'PHP', description: 'FPM + CLI with common extensions' },
  node: { label: 'Node.js', description: 'JavaScript runtime and npm' },
  python: { label: 'Python', description: 'Standalone Python with venv support' },
  go: { label: 'Go', description: 'Official Go toolchain' },
  java: { label: 'Java', description: 'OpenJDK / Temurin runtime' },
  apache: { label: 'Apache', description: 'Apache HTTP Server 2.4' },
  openlitespeed: { label: 'OpenLiteSpeed', description: 'High-performance web server' },
  redis: { label: 'Redis', description: 'In-memory cache server' },
  dbtools: { label: 'DB Tools', description: 'phpMyAdmin + Adminer with SSO' },
}

export function installEngineLabel(type?: string): string {
  if (!type) return 'Software'
  const meta = INSTALL_ENGINE_META[type]
  if (meta) return meta.label
  return type.charAt(0).toUpperCase() + type.slice(1)
}

export function installJobLabel(job: InstallJob): string {
  const type = job.payload?.type ?? (job.type === 'install_database_tools' ? 'dbtools' : job.type.replace(/^(install|remove)_/, ''))
  const version = job.payload?.version
  const label = installEngineLabel(type)
  if (job.type.includes('extension')) {
    const ext = job.payload?.name ? ` · ${job.payload.name} extension` : ' extension'
    return `${job.type === 'remove_extension' ? 'Removing' : 'Installing'} ${label} ${version ?? ''}${ext}`.replace(/\s+/g, ' ').trim()
  }
  if (job.type === 'remove_runtime') return `Removing ${label} ${version ?? ''}`.trim()
  return version && version !== 'latest' ? `${label} ${version}` : label
}

export function installEstimate(type: string, version: string): string {
  if (type === 'php') {
    const minor = Number.parseFloat(version)
    if (Number.isFinite(minor) && minor >= 8.4) return '5–20 min (may compile from source)'
    return '2–6 min'
  }
  if (type === 'dbtools') return '1–4 min'
  if (type === 'remove_runtime') return 'under 2 min'
  return '2–8 min'
}

export function installJobEstimate(job: InstallJob): string {
  if (installIsSourceBuild(job)) return '10–20 min (source build)'
  if (job.type === 'remove_runtime') return 'under 2 min'
  if (job.type.includes('extension')) return 'under 1 min'
  const type = job.payload?.type ?? (job.type === 'install_database_tools' ? 'dbtools' : '')
  return installEstimate(type, job.payload?.version ?? '')
}

export function installIsSourceBuild(job: InstallJob): boolean {
  return /compil/i.test(job.progress_step ?? '')
}

function timeValue(iso?: string | null): number | null {
  if (!iso) return null
  const t = new Date(iso).getTime()
  return Number.isNaN(t) ? null : t
}

export function installElapsedSeconds(job: InstallJob, now: number): number {
  const start = timeValue(job.claimed_at) ?? timeValue(job.created_at) ?? now
  const end = timeValue(job.finished_at) ?? now
  return Math.max(0, Math.round((end - start) / 1000))
}

export function installLastActivitySeconds(job: InstallJob, now: number): number | null {
  const last = timeValue(job.updated_at) ?? timeValue(job.claimed_at) ?? timeValue(job.created_at)
  if (last == null) return null
  return Math.max(0, Math.round((now - last) / 1000))
}

export function formatInstallDuration(seconds: number): string {
  const s = Math.max(0, Math.round(seconds))
  if (s < 60) return `${s}s`
  const m = Math.floor(s / 60)
  if (m < 60) return `${m}m ${s % 60}s`
  const h = Math.floor(m / 60)
  return `${h}h ${m % 60}m`
}

export function installTimeAgo(iso: string | null | undefined, now: number): string {
  const t = timeValue(iso)
  if (t == null) return 'just now'
  const s = Math.max(0, Math.round((now - t) / 1000))
  if (s < 60) return `${s}s ago`
  const m = Math.floor(s / 60)
  if (m < 60) return `${m}m ago`
  const h = Math.floor(m / 60)
  return `${h}h ago`
}

export interface InstallPhase {
  label: string
  state: 'done' | 'current' | 'error' | 'upcoming'
}

export function installPhases(job: InstallJob): InstallPhase[] {
  const php = job.payload?.type === 'php'
  const source = installIsSourceBuild(job)
  let labels: string[]
  if (job.type === 'remove_runtime') {
    labels = ['Queued', 'Removing', 'Cleaning up', 'Done']
  } else if (job.type.includes('extension')) {
    labels = ['Queued', 'Installing extension', 'Reloading PHP', 'Done']
  } else if (job.type === 'install_database_tools') {
    labels = ['Queued', 'Preparing', 'Installing tools', 'Configuring SSO', 'Done']
  } else if (php) {
    labels = ['Queued', 'Preparing', source ? 'Compiling from source' : 'Core packages', 'Extensions', 'Verifying', 'Done']
  } else {
    labels = ['Queued', 'Preparing', 'Installing', 'Verifying', 'Done']
  }

  const p = Math.min(100, Math.max(0, job.progress ?? 0))
  let current = 0
  if (job.status === 'success') {
    current = labels.length
  } else if (job.status === 'pending') {
    current = 0
  } else {
    if (job.type === 'remove_runtime') current = p < 20 ? 1 : p < 85 ? 2 : 3
    else if (job.type.includes('extension')) current = p < 30 ? 1 : p < 80 ? 2 : 3
    else if (job.type === 'install_database_tools') current = p < 25 ? 1 : p < 70 ? 2 : p < 95 ? 3 : 4
    else if (php) current = p < 15 ? 1 : p < 60 ? 2 : p < 85 ? 3 : p < 100 ? 4 : 5
    else current = p < 20 ? 1 : p < 85 ? 2 : 3
  }

  return labels.map((label, i) => {
    if (i < current) return { label, state: 'done' as const }
    if (i === current) {
      if (job.status === 'success') return { label, state: 'done' as const }
      if (job.status === 'failed') return { label, state: 'error' as const }
      return { label, state: 'current' as const }
    }
    return { label, state: 'upcoming' as const }
  })
}

function useTicker(active: boolean, intervalMs = 5000): number {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    if (!active) return
    setNow(Date.now())
    const t = window.setInterval(() => setNow(Date.now()), intervalMs)
    return () => window.clearInterval(t)
  }, [active, intervalMs])
  return now
}

function StatusPill({ job }: { job: InstallJob }) {
  const removing = job.type === 'remove_runtime' || job.type === 'remove_extension'
  if (job.status === 'success') {
    return <span className="badge-ok"><CheckCircle2 size={11} /> {removing ? 'Removed' : 'Installed'}</span>
  }
  if (job.status === 'failed') {
    return <span className="badge-off"><XCircle size={11} /> Failed</span>
  }
  if (job.status === 'pending') {
    return <span className="badge-warn"><Clock size={11} /> Queued</span>
  }
  return <span className="badge-warn"><Loader2 size={11} className="animate-spin" /> {removing ? 'Removing' : 'Installing'}</span>
}

function EngineMark({ type, size = 34 }: { type?: string; size?: number }) {
  return (
    <span
      className="grid flex-none place-items-center rounded-[9px] bg-brand-soft font-extrabold uppercase text-brand"
      style={{ width: size, height: size, fontSize: Math.max(9, size * 0.29) }}
    >
      {installEngineLabel(type).slice(0, 2)}
    </span>
  )
}

function PhaseTimeline({ job }: { job: InstallJob }) {
  const phases = installPhases(job)
  return (
    <ol className="flex flex-wrap items-center gap-x-1 gap-y-2" aria-label="Installation steps">
      {phases.map((phase, i) => (
        <li key={`${phase.label}-${i}`} className="flex items-center gap-1">
          <span className="flex items-center gap-1.5">
            {phase.state === 'done' ? (
              <span className="grid h-[17px] w-[17px] place-items-center rounded-full bg-ok-soft text-ok"><Check size={10} /></span>
            ) : phase.state === 'error' ? (
              <span className="grid h-[17px] w-[17px] place-items-center rounded-full bg-danger-soft text-danger"><XCircle size={10} /></span>
            ) : phase.state === 'current' ? (
              <span className="grid h-[17px] w-[17px] place-items-center rounded-full bg-brand/10 text-brand"><Loader2 size={10} className="animate-spin" /></span>
            ) : (
              <span className="grid h-[17px] w-[17px] place-items-center rounded-full bg-surface-2 text-muted"><span className="h-1 w-1 rounded-full bg-current" /></span>
            )}
            <span className={
              phase.state === 'current' ? 'text-[10.5px] font-bold text-brand'
                : phase.state === 'error' ? 'text-[10.5px] font-bold text-danger'
                  : phase.state === 'done' ? 'text-[10.5px] font-semibold text-ink'
                    : 'text-[10.5px] text-muted'
            }>
              {phase.label}
            </span>
          </span>
          {i < phases.length - 1 && <ChevronRight size={10} className="text-muted/60" />}
        </li>
      ))}
    </ol>
  )
}

function ProgressBar({ job }: { job: InstallJob }) {
  const pct = job.status === 'success' ? 100 : Math.min(100, Math.max(0, job.progress ?? 0))
  return (
    <div
      className="h-2 overflow-hidden rounded-full bg-app"
      role="progressbar"
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={pct}
      aria-label={`${installJobLabel(job)} ${pct}% complete`}
    >
      <div
        className={`h-full rounded-full transition-[width] duration-700 ${
          job.status === 'failed' ? 'bg-danger' : job.status === 'success' ? 'bg-ok' : 'bg-brand'
        }`}
        style={{ width: `${Math.max(4, pct)}%` }}
      />
    </div>
  )
}

export function InstallProgressInline({ job, serverName, onOpen }: {
  job: InstallJob
  serverName?: string
  onOpen?: () => void
}) {
  const running = job.status === 'running' || job.status === 'pending'
  const now = useTicker(running)
  const pct = job.status === 'success' ? 100 : job.status === 'failed' ? 100 : Math.min(100, Math.max(0, job.progress ?? 0))
  const barPct = Math.max(4, pct)
  const elapsed = formatInstallDuration(installElapsedSeconds(job, now))
  const removing = job.type === 'remove_runtime' || job.type === 'remove_extension'
  const step = job.status === 'failed'
    ? (job.error || 'Installation failed')
    : job.progress_step || (job.status === 'pending' ? 'Waiting for the agent…' : job.status === 'success' ? (removing ? 'Removed successfully' : 'Installed successfully') : (removing ? 'Removing…' : 'Installing…'))

  const content = (
    <>
      <div className="flex items-center gap-2">
        <EngineMark type={job.payload?.type} size={28} />
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-2">
            <span className="truncate text-[12.5px] font-bold text-ink">{installJobLabel(job)}</span>
            <StatusPill job={job} />
          </div>
          <div className={`mt-0.5 truncate text-[10.5px] ${job.status === 'failed' ? 'text-danger' : 'text-muted'}`} title={step}>
            {step}
          </div>
        </div>
        <span className={`text-[11px] font-bold tabular-nums ${job.status === 'failed' ? 'text-danger' : job.status === 'success' ? 'text-ok' : 'text-brand'}`}>
          {pct}%
        </span>
      </div>
      <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-app">
        <div
          className={`h-full rounded-full transition-all duration-500 ${job.status === 'failed' ? 'bg-danger' : job.status === 'success' ? 'bg-ok' : 'bg-brand'}`}
          style={{ width: `${barPct}%` }}
        />
      </div>
      <div className="mt-1.5 flex items-center justify-between gap-2 text-[10px] text-muted">
        <span className="truncate">{[serverName, elapsed].filter(Boolean).join(' · ')}</span>
        <span className="shrink-0">{job.status === 'success' ? 'Done' : running ? installJobEstimate(job) : ''}</span>
      </div>
    </>
  )

  const cls = 'w-full rounded-[10px] border border-line bg-surface-2 px-3 py-2.5 text-left'
  if (onOpen) {
    return (
      <button type="button" onClick={onOpen} className={`${cls} transition hover:border-brand/40 hover:bg-brand/5`} aria-label={`Open details for ${installJobLabel(job)}`}>
        {content}
      </button>
    )
  }
  return <div className={cls}>{content}</div>
}

export function InstallProgressModal({ open, job, serverName, onClose, onRetry, onOpenList }: {
  open: boolean
  job: InstallJob | null
  serverName?: string
  onClose: () => void
  onRetry?: (job: InstallJob) => void
  onOpenList?: () => void
}) {
  const running = !!job && (job.status === 'running' || job.status === 'pending')
  const now = useTicker(open && running, 1000)
  const [details, setDetails] = useState(false)
  const [copied, setCopied] = useState(false)
  const jobId = job?.id

  useEffect(() => {
    setDetails(false)
    setCopied(false)
  }, [jobId])

  const label = job ? installJobLabel(job) : ''
  const subject = label.replace(/^(Installing|Removing) /, '')
  const elapsed = job ? formatInstallDuration(installElapsedSeconds(job, now)) : ''
  const lastActivity = job ? installLastActivitySeconds(job, now) : null
  const stale = running && lastActivity != null && lastActivity > 60

  const copyDetails = useCallback(() => {
    if (!job) return
    const text = JSON.stringify(job, null, 2)
    void navigator.clipboard?.writeText(text).then(() => setCopied(true)).catch(() => undefined)
  }, [job])

  const footer = job ? (
    <>
      {onOpenList && (
        <button className="btn-ghost mr-auto" onClick={onOpenList}>
          <ListChecks size={13} /> All installations
        </button>
      )}
      {job.status === 'failed' && onRetry && (
        <button className="btn-brand" onClick={() => onRetry(job)}>
          <RotateCw size={13} /> Retry
        </button>
      )}
      <button className={job.status === 'failed' ? 'btn-ghost' : 'btn-brand'} onClick={onClose}>
        {job.status === 'success' ? 'Done' : job.status === 'failed' ? 'Close' : 'Minimize'}
      </button>
    </>
  ) : undefined

  return (
    <Modal
      open={open && !!job}
      onClose={onClose}
      title={job?.type.startsWith('remove_') ? 'Removal progress' : 'Installation progress'}
      subtitle={job ? `${label}${serverName ? ` on ${serverName}` : ''}` : undefined}
      width="max-w-[560px]"
      footer={footer}
    >
      {job && (
        <div className="space-y-4">
          <div className="flex items-center gap-3">
            <EngineMark type={job.payload?.type} size={38} />
            <div className="min-w-0 flex-1">
              <div className="flex flex-wrap items-center gap-2">
                <span className="text-[15px] font-extrabold tracking-[-.01em] text-ink">{label}</span>
                <StatusPill job={job} />
              </div>
              <div className="mt-0.5 flex flex-wrap items-center gap-x-2 text-[11px] text-muted">
                {serverName && <span className="flex items-center gap-1"><ServerIcon size={11} /> {serverName}</span>}
                <span className="flex items-center gap-1"><Timer size={11} /> {job.status === 'pending' ? 'Waiting' : elapsed}{job.status === 'success' ? ' total' : ''}</span>
                {job.attempts != null && job.attempts > 1 && <span>Attempt {job.attempts}</span>}
              </div>
            </div>
          </div>

          <PhaseTimeline job={job} />

          <div className="space-y-1.5">
            <ProgressBar job={job} />
            <div className="flex items-center justify-between text-[10.5px] text-muted">
              <span>{job.type.startsWith('remove_') ? 'Removing software' : 'Installing software'}</span>
              <span className="font-bold tabular-nums text-ink">{job.status === 'success' ? 100 : Math.min(100, Math.max(0, job.progress ?? 0))}%</span>
            </div>
          </div>

          <div aria-live="polite" className="rounded-[11px] border border-line bg-surface-2 px-3.5 py-3">
            {job.status === 'success' ? (
              <div className="flex items-start gap-2">
                <CheckCircle2 size={15} className="mt-0.5 flex-none text-ok" />
                <div>
                  <div className="text-[12.5px] font-bold text-ok">{job.type.startsWith('remove_') ? 'Removed successfully' : 'Installed successfully'}</div>
                  <div className="mt-0.5 text-[11px] text-muted">
                    {job.type.startsWith('remove_')
                      ? `${subject} was removed from ${serverName ?? 'the server'}${elapsed ? ` in ${elapsed}` : ''}.`
                      : `${subject} is ready on ${serverName ?? 'the server'}${elapsed ? ` — finished in ${elapsed}` : ''}.`}
                  </div>
                </div>
              </div>
            ) : job.status === 'failed' ? (
              <div className="flex items-start gap-2" role="alert">
                <AlertTriangle size={15} className="mt-0.5 flex-none text-danger" />
                <div className="min-w-0">
                  <div className="text-[12.5px] font-bold text-danger">{job.type.startsWith('remove_') ? 'Removal failed' : 'Installation failed'}</div>
                  <div className="mt-0.5 break-words text-[11px] leading-relaxed text-danger">{job.error || 'The agent did not report a reason.'}</div>
                </div>
              </div>
            ) : (
              <div className="flex items-start gap-2">
                {job.status === 'pending'
                  ? <Clock size={15} className="mt-0.5 flex-none text-warn" />
                  : <Loader2 size={15} className="mt-0.5 flex-none animate-spin text-brand" />}
                <div className="min-w-0">
                  <div className="text-[12.5px] font-bold text-ink">
                    {job.status === 'pending' ? 'Queued for the agent' : (job.progress_step || 'Working…')}
                  </div>
                  <div className="mt-0.5 text-[11px] text-muted">
                    {job.status === 'pending'
                      ? 'The install starts as soon as the server agent is free.'
                      : lastActivity != null
                        ? `Last activity ${formatInstallDuration(lastActivity)} ago · usually ${installJobEstimate(job)}`
                        : `Usually ${installJobEstimate(job)}`}
                  </div>
                  {(stale || installIsSourceBuild(job)) && (
                    <div className="mt-1.5 rounded-[8px] border border-[#ffe8b1] bg-warn-soft px-2.5 py-2 text-[10.5px] leading-relaxed text-warn">
                      This step is taking longer than usual. Source builds can take 10–20 minutes and may pause while compiling — no action is needed, and you can close this window while it keeps running.
                    </div>
                  )}
                </div>
              </div>
            )}
          </div>

          <div>
            <div className="flex items-center justify-between">
              <button className="text-[10.5px] font-semibold text-muted underline-offset-2 hover:text-ink hover:underline" onClick={() => setDetails((v) => !v)}>
                {details ? 'Hide details' : 'Show details'}
              </button>
              <button className="flex items-center gap-1 text-[10.5px] font-semibold text-muted underline-offset-2 hover:text-ink hover:underline" onClick={copyDetails}>
                <Copy size={11} /> {copied ? 'Copied' : 'Copy'}
              </button>
            </div>
            {details && (
              <div className="mt-1.5 space-y-1 rounded-[8px] bg-app px-2.5 py-2 font-mono text-[10px] leading-relaxed text-muted">
                <div>job: {job.id}</div>
                <div>stage: {job.progress_step || '—'}</div>
                <div>attempt: {job.attempts ?? 0}/{job.max_attempts ?? 0}</div>
                <div>updated: {job.updated_at ?? '—'}</div>
                {job.error && <div className="break-words text-danger">error: {job.error}</div>}
              </div>
            )}
          </div>
        </div>
      )}
    </Modal>
  )
}

export function InstallationsListModal({ open, onClose, jobs, servers, onOpenJob }: {
  open: boolean
  onClose: () => void
  jobs: InstallJob[]
  servers: InstallServerRef[]
  onOpenJob: (job: InstallJob) => void
}) {
  const now = useTicker(open, 10000)
  const serverName = (id: string) => servers.find((s) => s.id === id)?.name
  const active = useMemo(
    () => jobs.filter((j) => j.status === 'running' || j.status === 'pending')
      .sort((a, b) => (timeValue(a.created_at) ?? 0) - (timeValue(b.created_at) ?? 0)),
    [jobs],
  )
  const recent = useMemo(
    () => jobs.filter((j) => j.status === 'success' || j.status === 'failed')
      .sort((a, b) => (timeValue(b.finished_at) ?? timeValue(b.created_at) ?? 0) - (timeValue(a.finished_at) ?? timeValue(a.created_at) ?? 0))
      .slice(0, 8),
    [jobs],
  )

  return (
    <Modal
      open={open}
      onClose={onClose}
      title="Installations"
      subtitle={`${active.length} active · ${recent.length} recent`}
      width="max-w-[600px]"
      footer={<button className="btn-ghost" onClick={onClose}>Close</button>}
    >
      <div className="max-h-[62vh] space-y-4 overflow-y-auto pr-0.5">
        <section>
          <div className="mb-2 flex items-center gap-1.5 text-[10.5px] font-bold uppercase tracking-[.06em] text-muted">
            <Loader2 size={11} className={active.length > 0 ? 'animate-spin text-brand' : ''} /> Active
          </div>
          {active.length === 0 ? (
            <div className="rounded-[10px] border border-dashed border-line px-3.5 py-4 text-center text-[11.5px] text-muted">
              Nothing is installing right now.
            </div>
          ) : (
            <div className="space-y-2">
              {active.map((job) => (
                <InstallProgressInline key={job.id} job={job} serverName={serverName(job.server_id)} onOpen={() => onOpenJob(job)} />
              ))}
            </div>
          )}
        </section>

        <section>
          <div className="mb-2 flex items-center gap-1.5 text-[10.5px] font-bold uppercase tracking-[.06em] text-muted">
            <ListChecks size={11} /> Recent
          </div>
          {recent.length === 0 ? (
            <div className="rounded-[10px] border border-dashed border-line px-3.5 py-4 text-center text-[11.5px] text-muted">
              Completed installations and removals will show up here.
            </div>
          ) : (
            <div className="divide-y divide-line rounded-[10px] border border-line">
              {recent.map((job) => (
                <button
                  key={job.id}
                  type="button"
                  onClick={() => onOpenJob(job)}
                  className="flex w-full items-center gap-2.5 px-3 py-2.5 text-left transition hover:bg-surface-2"
                >
                  {job.status === 'success'
                    ? <CheckCircle2 size={15} className="flex-none text-ok" />
                    : <XCircle size={15} className="flex-none text-danger" />}
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-[12px] font-bold text-ink">{installJobLabel(job)}</span>
                    <span className="block truncate text-[10px] text-muted">
                      {[serverName(job.server_id), installTimeAgo(job.finished_at ?? job.updated_at ?? job.created_at, now)].filter(Boolean).join(' · ')}
                    </span>
                  </span>
                  <span className={`text-[10px] font-bold ${job.status === 'success' ? 'text-ok' : 'text-danger'}`}>
                    {job.status === 'success' ? (job.type.startsWith('remove_') ? 'Removed' : 'Installed') : 'Failed'}
                  </span>
                  <ChevronRight size={12} className="flex-none text-muted" />
                </button>
              ))}
            </div>
          )}
        </section>
      </div>
    </Modal>
  )
}

export function InstallationsDock({ jobs, servers, onOpen }: {
  jobs: InstallJob[]
  servers: InstallServerRef[]
  onOpen: () => void
}) {
  const now = useTicker(jobs.length > 0, 5000)
  const active = jobs.filter((j) => j.status === 'running' || j.status === 'pending')
  if (active.length === 0) return null
  const current = active.find((j) => j.status === 'running') ?? active[0]
  const serverName = servers.find((s) => s.id === current.server_id)?.name
  const pct = Math.min(100, Math.max(0, current.progress ?? 0))
  const elapsed = formatInstallDuration(installElapsedSeconds(current, now))

  return (
    <div className="pointer-events-none fixed bottom-4 left-1/2 z-[95] w-[min(560px,calc(100vw-2rem))] -translate-x-1/2">
      <button
        type="button"
        onClick={onOpen}
        className="pointer-events-auto group w-full rounded-[14px] border border-line bg-white px-3.5 py-3 text-left shadow-modal transition hover:border-brand/40"
        aria-label={`${active.length} software change${active.length > 1 ? 's' : ''} in progress. Open installations.`}
      >
        <div className="flex items-center gap-2.5">
          <span className="grid h-[30px] w-[30px] flex-none place-items-center rounded-[9px] bg-brand-soft text-brand">
            <Loader2 size={14} className="animate-spin" />
          </span>
          <span className="min-w-0 flex-1">
            <span className="flex items-center gap-2">
              <span className="truncate text-[12px] font-bold text-ink">
                {active.length > 1
                  ? `${active.length} software changes in progress`
                  : (/^(Installing|Removing)/.test(installJobLabel(current)) ? installJobLabel(current) : `Installing ${installJobLabel(current)}`)}
              </span>
              {active.length === 1 && serverName && <span className="hidden truncate text-[10px] text-muted sm:inline">on {serverName}</span>}
            </span>
            <span className="mt-0.5 block truncate text-[10px] text-muted">
              {current.progress_step || (current.status === 'pending' ? 'Queued — waiting for the agent' : 'Working…')} · {elapsed}
            </span>
          </span>
          <span className="text-[11px] font-bold tabular-nums text-brand">{pct}%</span>
          <ChevronUp size={14} className="flex-none text-muted transition group-hover:text-brand" />
        </div>
        <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-app">
          <div className="h-full rounded-full bg-brand transition-[width] duration-700" style={{ width: `${Math.max(4, pct)}%` }} />
        </div>
      </button>
    </div>
  )
}

function catalogLabel(c: InstallCatalogItem): string {
  return c.label ?? installEngineLabel(c.type)
}

function catalogDescription(c: InstallCatalogItem): string {
  return c.description ?? INSTALL_ENGINE_META[c.type]?.description ?? 'Managed software'
}

function pickVersion(c: InstallCatalogItem, serverId: string, installed: Set<string>): string {
  const def = c.defaultVersion && c.versions.includes(c.defaultVersion) ? c.defaultVersion : c.versions[0] ?? ''
  if (!serverId || !installed.has(`${serverId}|${c.type}|${def}`)) return def
  return c.versions.find((v) => !installed.has(`${serverId}|${c.type}|${v}`)) ?? def
}

export function InstallSoftwareWizard({ open, onClose, servers, catalog, installed, busy, error, onInstall }: {
  open: boolean
  onClose: () => void
  servers: InstallServerRef[]
  catalog: InstallCatalogItem[]
  installed: InstallRuntimeRef[]
  busy?: boolean
  error?: string
  onInstall: (choice: InstallChoice) => void | Promise<void>
}) {
  const installedSet = useMemo(
    () => new Set(installed.map((r) => `${r.server_id}|${r.type}|${r.version}`)),
    [installed],
  )
  const [serverId, setServerId] = useState('')
  const [type, setType] = useState('')
  const [version, setVersion] = useState('')

  const eligibleServers = servers.filter((s) => !s.status || s.status === 'online')

  useEffect(() => {
    if (!open) return
    const firstServer = eligibleServers[0]?.id ?? ''
    const first = catalog[0]
    setServerId(firstServer)
    setType(first?.type ?? '')
    setVersion(first ? pickVersion(first, firstServer, installedSet) : '')
  }, [open]) // eslint-disable-line react-hooks/exhaustive-deps

  const selected = catalog.find((c) => c.type === type)
  const selectedVersions = selected?.versions ?? []
  const selectedInstalled = selectedVersions.filter((v) => installedSet.has(`${serverId}|${type}|${v}`)).length
  const alreadyInstalled = !!serverId && !!type && !!version && installedSet.has(`${serverId}|${type}|${version}`)
  const server = eligibleServers.find((s) => s.id === serverId)
  const canInstall = !!serverId && !!type && !!version && !alreadyInstalled && !busy

  const chooseType = (c: InstallCatalogItem) => {
    setType(c.type)
    setVersion(pickVersion(c, serverId, installedSet))
  }

  const chooseServer = (id: string) => {
    setServerId(id)
    if (selected) setVersion(pickVersion(selected, id, installedSet))
  }

  const submit = () => {
    if (!canInstall) return
    void onInstall({ serverId, type, version })
  }

  const footer = (
    <>
      <button className="btn-ghost" onClick={onClose} disabled={busy}>Cancel</button>
      <button className="btn-brand" onClick={submit} disabled={!canInstall}>
        {busy ? <><Loader2 size={14} className="animate-spin" /> Starting…</> : <><Package size={14} /> Start installation</>}
      </button>
    </>
  )

  return (
    <Modal
      open={open}
      onClose={onClose}
      title="Install software"
      subtitle="Installed once per server, then shared by every site on it."
      width="max-w-[660px]"
      footer={footer}
    >
      <div className="space-y-4">
        <ErrorNote message={error} />

        {eligibleServers.length === 0 ? (
          <div className="rounded-[11px] border border-dashed border-line px-4 py-8 text-center">
            <ServerIcon size={22} className="mx-auto mb-2 text-muted" />
            <div className="text-[13px] font-bold text-ink">No online servers</div>
            <div className="mt-1 text-[11.5px] text-muted">Connect a server first — software installs through its agent.</div>
          </div>
        ) : (
          <>
            <Field label="Server">
              <Select
                value={serverId}
                onChange={chooseServer}
                options={eligibleServers.map((s) => ({ value: s.id, label: s.name }))}
                placeholder="Choose a server…"
              />
            </Field>

            <div>
              <div className="mb-1.5 flex items-end justify-between gap-2">
                <span className="text-[11px] font-bold text-ink">Software</span>
                <span className="text-[10px] text-muted">Pick one, then choose a version</span>
              </div>
              <div className="grid max-h-[34vh] grid-cols-1 gap-2 overflow-y-auto pr-1 sm:grid-cols-2">
                {catalog.map((c) => {
                  const active = c.type === type
                  const installedHere = c.versions.filter((v) => installedSet.has(`${serverId}|${c.type}|${v}`)).length
                  return (
                    <button
                      key={c.type}
                      type="button"
                      onClick={() => chooseType(c)}
                      aria-pressed={active}
                      className={`flex items-start gap-2.5 rounded-[10px] border px-3 py-2.5 text-left transition ${
                        active ? 'border-brand bg-brand/5 ring-1 ring-brand/20' : 'border-line bg-white hover:border-brand/40 hover:bg-surface-2'
                      }`}
                    >
                      <EngineMark type={c.type} size={30} />
                      <span className="min-w-0 flex-1">
                        <span className="flex items-center gap-1.5">
                          <span className="truncate text-[12px] font-bold text-ink">{catalogLabel(c)}</span>
                          {installedHere > 0 && (
                            <span className="shrink-0 rounded-full bg-ok-soft px-1.5 py-0.5 text-[9px] font-bold text-ok">
                              {installedHere === c.versions.length ? 'Installed' : `${installedHere}/${c.versions.length}`}
                            </span>
                          )}
                        </span>
                        <span className="mt-0.5 block text-[10px] leading-snug text-muted">{catalogDescription(c)}</span>
                      </span>
                    </button>
                  )
                })}
              </div>
            </div>

            {selected && (
              <div>
                <div className="mb-1.5 flex items-end justify-between gap-2">
                  <span className="text-[11px] font-bold text-ink">Version</span>
                  <span className="text-[10px] text-muted">Installed versions are disabled</span>
                </div>
                <div className="flex flex-wrap gap-1.5">
                  {selectedVersions.map((v) => {
                    const isInstalled = installedSet.has(`${serverId}|${type}|${v}`)
                    const active = v === version
                    return (
                      <button
                        key={v}
                        type="button"
                        onClick={() => setVersion(v)}
                        disabled={isInstalled}
                        aria-pressed={active}
                        className={`flex items-center gap-1.5 rounded-[8px] border px-2.5 py-1.5 text-[11px] font-bold transition disabled:cursor-not-allowed disabled:opacity-60 ${
                          active ? 'border-brand bg-brand text-white' : 'border-line bg-white text-ink hover:border-brand/40'
                        }`}
                      >
                        {isInstalled && <Check size={11} />}
                        {v}
                        {isInstalled && <span className="text-[9px] font-semibold opacity-80">installed</span>}
                      </button>
                    )
                  })}
                </div>
                {selectedInstalled === selectedVersions.length && (
                  <div className="mt-1.5 text-[10.5px] text-muted">Every {catalogLabel(selected)} version is already installed on this server.</div>
                )}
              </div>
            )}

            <div className="rounded-[11px] border border-line bg-surface-2 px-3.5 py-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span className="text-[12px] font-bold text-ink">
                  {server?.name ?? 'Server'} · {catalogLabel(selected ?? { type, versions: [] })} {version}
                </span>
                <span className="flex items-center gap-1 text-[10.5px] font-semibold text-muted">
                  <Timer size={11} /> {installEstimate(type, version)}
                </span>
              </div>
              <div className="mt-1 text-[10.5px] leading-relaxed text-muted">
                Runs in the background — you can close this window after starting. Some newer versions are compiled from source and take 10–20 minutes.
              </div>
              {alreadyInstalled && (
                <div className="mt-1.5 text-[10.5px] font-semibold text-warn">This version is already installed on the selected server.</div>
              )}
            </div>
          </>
        )}
      </div>
    </Modal>
  )
}

// ───────────────────────────────────────────── shared installations state ──

const PRIMARY_INSTALL_TYPES = new Set(['install_runtime', 'remove_runtime', 'install_database_tools'])

function isActiveJob(job: InstallJob): boolean {
  return job.status === 'running' || job.status === 'pending'
}

function jobEngine(job: InstallJob): string {
  return job.payload?.type ?? (job.type === 'install_database_tools' ? 'dbtools' : job.type.replace(/^(install|remove)_/, ''))
}

export function installJobResultText(job: InstallJob): string {
  const label = installJobLabel(job)
  if (job.type === 'remove_runtime') return `${label.replace(/^Removing /, '')} removed`
  return `${label} installed`
}

export interface InstallationsAdapter {
  loadJobs: () => Promise<InstallJob[]>
  loadFleet: () => Promise<{ servers: InstallServerRef[]; runtimes: InstallationRuntime[] }>
  queueInstall: (choice: InstallChoice, server: InstallServerRef | undefined) => Promise<void>
  retryJob: (job: InstallJob) => Promise<void>
}

export interface InstallationsContextValue {
  jobs: InstallJob[]
  servers: InstallServerRef[]
  runtimes: InstallationRuntime[]
  loading: boolean
  refresh: () => Promise<void>
  openJob: (job: InstallJob) => void
  openList: () => void
  openWizard: () => void
}

const InstallationsContext = createContext<InstallationsContextValue | null>(null)

export function useInstallations(): InstallationsContextValue {
  const value = useContext(InstallationsContext)
  if (!value) throw new Error('useInstallations must be used inside <InstallationsProvider>')
  return value
}

export function InstallationsProvider({ adapter, catalog, enabled = true, children }: {
  adapter: InstallationsAdapter
  catalog: InstallCatalogItem[]
  enabled?: boolean
  children: ReactNode
}) {
  const [jobs, setJobs] = useState<InstallJob[]>([])
  const [servers, setServers] = useState<InstallServerRef[]>([])
  const [runtimes, setRuntimes] = useState<InstallationRuntime[]>([])
  const [loading, setLoading] = useState(true)
  const [selected, setSelected] = useState<InstallJob | null>(null)
  const [progressOpen, setProgressOpen] = useState(false)
  const [listOpen, setListOpen] = useState(false)
  const [wizardOpen, setWizardOpen] = useState(false)
  const [wizardBusy, setWizardBusy] = useState(false)
  const [wizardError, setWizardError] = useState('')

  const jobsRef = useRef<InstallJob[]>([])
  const previousStatus = useRef<Map<string, InstallJobStatus>>(new Map())
  const initialized = useRef(false)
  const activeRef = useRef(false)
  const refreshSeq = useRef(0)
  const polling = useRef(false)

  const applyJobs = useCallback((next: InstallJob[]) => {
    if (initialized.current) {
      for (const job of next) {
        const before = previousStatus.current.get(job.id)
        if (!before || (before !== 'running' && before !== 'pending')) continue
        if (!PRIMARY_INSTALL_TYPES.has(job.type)) continue
        if (job.status === 'success') pushToast('success', installJobResultText(job))
        else if (job.status === 'failed') pushToast('error', `${installJobLabel(job)} failed${job.error ? ` — ${job.error}` : ''}`)
      }
    }
    previousStatus.current = new Map(next.map((j) => [j.id, j.status]))
    initialized.current = true
    jobsRef.current = next
    setJobs(next)
  }, [])

  const refreshNow = useCallback(async (): Promise<InstallJob[]> => {
    const seq = ++refreshSeq.current
    setLoading(true)
    try {
      const [nextJobs, fleet] = await Promise.all([adapter.loadJobs(), adapter.loadFleet()])
      if (seq === refreshSeq.current) {
        applyJobs(nextJobs)
        setServers(fleet.servers)
        setRuntimes(fleet.runtimes)
      }
      return nextJobs
    } finally {
      if (seq === refreshSeq.current) setLoading(false)
    }
  }, [adapter, applyJobs])

  const refresh = useCallback(async () => {
    try {
      await refreshNow()
    } catch (ex: any) {
      pushToast('error', ex?.message ?? 'Failed to refresh installations')
    }
  }, [refreshNow])

  // Poll while the provider is mounted. Jobs are cheap; the fleet (servers +
  // runtimes) is only re-read while something is installing and once after the
  // last job finishes, so idle pages make one small request every 5s.
  useEffect(() => {
    if (!enabled) {
      setLoading(false)
      return
    }
    let cancelled = false
    let timer = 0

    const tick = async (full: boolean) => {
      if (polling.current) return
      polling.current = true
      if (full) setLoading(true)
      try {
        const nextJobs = await adapter.loadJobs()
        if (cancelled) return
        applyJobs(nextJobs)
        const active = nextJobs.some(isActiveJob)
        if (full || active || activeRef.current) {
          const fleet = await adapter.loadFleet()
          if (cancelled) return
          setServers(fleet.servers)
          setRuntimes(fleet.runtimes)
        }
        activeRef.current = active
      } catch {
        // Keep the last good snapshot; the manual refresh surfaces errors.
      } finally {
        polling.current = false
        if (full) setLoading(false)
      }
    }

    void tick(true)
    timer = window.setInterval(() => { void tick(false) }, 5000)
    return () => {
      cancelled = true
      window.clearInterval(timer)
    }
  }, [enabled, adapter, applyJobs])

  // Keep the open progress modal live as the selected job advances.
  useEffect(() => {
    if (!progressOpen || !selected) return
    const latest = jobs.find((j) => j.id === selected.id)
    if (!latest) return
    if (
      latest.status !== selected.status ||
      latest.progress !== selected.progress ||
      latest.progress_step !== selected.progress_step ||
      latest.updated_at !== selected.updated_at
    ) {
      setSelected(latest)
    }
  }, [jobs, progressOpen, selected])

  const openJob = useCallback((job: InstallJob) => {
    const latest = jobsRef.current.find((j) => j.id === job.id) ?? job
    setSelected(latest)
    setProgressOpen(true)
    setListOpen(false)
  }, [])

  const openList = useCallback(() => setListOpen(true), [])

  const openWizard = useCallback(() => {
    setWizardError('')
    setWizardOpen(true)
  }, [])

  const queueInstall = useCallback(async (choice: InstallChoice) => {
    const server = servers.find((s) => s.id === choice.serverId)
    setWizardBusy(true)
    setWizardError('')
    try {
      await adapter.queueInstall(choice, server)
      pushToast('success', `${installEngineLabel(choice.type)}${choice.version && choice.version !== 'latest' ? ` ${choice.version}` : ''} — install queued`)
      setWizardOpen(false)
      const next = await refreshNow().catch(() => null)
      const target = next?.find((j) =>
        isActiveJob(j) &&
        j.server_id === choice.serverId &&
        jobEngine(j) === choice.type &&
        (j.payload?.version === choice.version || choice.version === 'latest'),
      )
      if (target) {
        setSelected(target)
        setProgressOpen(true)
      } else {
        setListOpen(true)
      }
    } catch (ex: any) {
      const message = ex?.message ?? 'Failed to queue installation'
      setWizardError(message)
      pushToast('error', message)
    } finally {
      setWizardBusy(false)
    }
  }, [adapter, servers, refreshNow])

  const retryJob = useCallback(async (job: InstallJob) => {
    try {
      await adapter.retryJob(job)
      pushToast('success', `${installJobLabel(job)} — retry queued`)
      const next = await refreshNow().catch(() => null)
      const target = next?.find((j) =>
        isActiveJob(j) && j.server_id === job.server_id && jobEngine(j) === jobEngine(job),
      )
      setSelected(target ?? null)
      setProgressOpen(!!target)
      if (!target) setListOpen(true)
    } catch (ex: any) {
      pushToast('error', ex?.message ?? 'Retry failed')
    }
  }, [adapter, refreshNow])

  const installed = useMemo(
    () => runtimes
      .filter((r) => r.status === 'available' || r.status === 'installing' || r.status === 'removing')
      .map((r) => ({ server_id: r.server_id, type: r.type, version: r.version })),
    [runtimes],
  )

  const value = useMemo<InstallationsContextValue>(
    () => ({ jobs, servers, runtimes, loading, refresh, openJob, openList, openWizard }),
    [jobs, servers, runtimes, loading, refresh, openJob, openList, openWizard],
  )

  const selectedServer = selected ? servers.find((s) => s.id === selected.server_id)?.name : undefined
  const canRetry = !!selected && (selected.type === 'install_runtime' || selected.type === 'install_database_tools')

  return (
    <InstallationsContext.Provider value={value}>
      {children}
      <InstallationsDock jobs={jobs} servers={servers} onOpen={openList} />
      <InstallationsListModal
        open={listOpen}
        onClose={() => setListOpen(false)}
        jobs={jobs}
        servers={servers}
        onOpenJob={openJob}
      />
      <InstallProgressModal
        open={progressOpen}
        job={selected}
        serverName={selectedServer}
        onClose={() => setProgressOpen(false)}
        onRetry={canRetry ? retryJob : undefined}
        onOpenList={() => {
          setProgressOpen(false)
          setListOpen(true)
        }}
      />
      <InstallSoftwareWizard
        open={wizardOpen}
        onClose={() => setWizardOpen(false)}
        servers={servers}
        catalog={catalog}
        installed={installed}
        busy={wizardBusy}
        error={wizardError}
        onInstall={queueInstall}
      />
    </InstallationsContext.Provider>
  )
}
