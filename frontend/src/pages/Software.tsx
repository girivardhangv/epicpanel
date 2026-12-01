import { useCallback, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { Package, Plus, Trash2, Server as ServerIcon, RefreshCw, Loader2, Puzzle, ChevronDown, Boxes, ListChecks } from 'lucide-react'
import { api } from '@/lib/api'
import { useAuth } from '@/context/AuthContext'
import { Card, StatusBadge, EmptyState, SkeletonRows } from '@/components/cards'
import { Modal, Field, Select } from '@/components/ui'
import { pushToast } from '@/components/ref'
import {
  InstallProgressInline, useInstallations, installEngineLabel,
} from '@epicpanel/ui'
import type { InstallJob, InstallationRuntime } from '@epicpanel/ui'
import { confirmAction } from '@/lib/confirm'

interface PhpExtension {
  id: string
  name: string
  status: string
  error_message?: string
}

interface ExtCatalogItem {
  name: string
  label: string
}

export function SoftwarePage() {
  const { org, user } = useAuth()
  const { jobs, servers, runtimes, loading, refresh, openJob, openList, openWizard } = useInstallations()
  const [err, setErr] = useState('')
  const [mutating, setMutating] = useState('')
  const [extFor, setExtFor] = useState<InstallationRuntime | null>(null)
  const [exts, setExts] = useState<PhpExtension[] | null>(null)
  const [extCatalog, setExtCatalog] = useState<ExtCatalogItem[]>([])
  const [extBusy, setExtBusy] = useState('')
  const [lsphpVersion, setLsphpVersion] = useState('8.3')
  const isAdmin = !!user?.is_platform_admin

  const eligibleServers = servers.filter((s) => s.status === 'online')
  const activeJobs = useMemo(
    () => jobs.filter((j) => j.status === 'running' || j.status === 'pending'),
    [jobs],
  )

  const matchJob = (r: InstallationRuntime): InstallJob | undefined =>
    jobs.find((j) => {
      if (j.server_id !== r.server_id) return false
      if (j.status !== 'running' && j.status !== 'pending' && j.status !== 'failed') return false
      if (j.status === 'failed' && r.status !== 'failed') return false
      if (j.type === 'install_database_tools') return r.type === 'dbtools'
      if (j.type !== 'install_runtime' && j.type !== 'remove_runtime') return false
      return j.payload?.type === r.type && (j.payload?.version === r.version || r.version === 'latest')
    })

  const retry = async (r: InstallationRuntime) => {
    if (!org) return
    setErr('')
    setMutating(r.id)
    try {
      await api.post(`/v1/organizations/${org.id}/servers/${r.server_id}/runtimes`, { type: r.type, version: r.version })
      pushToast('success', `${installEngineLabel(r.type)} ${r.version} — retry queued`)
      await refresh()
    } catch (ex: any) {
      setErr(ex.message ?? 'Failed to retry installation')
    } finally {
      setMutating('')
    }
  }

  const remove = async (r: InstallationRuntime) => {
    if (!org) return
    if (!(await confirmAction({ title: 'Remove Runtime', message: `Remove ${installEngineLabel(r.type)} ${r.version} from this server?`, confirmLabel: 'Remove' }))) return
    setMutating(r.id)
    try {
      await api.del(`/v1/organizations/${org.id}/servers/${r.server_id}/runtimes/${r.id}`)
      pushToast('success', `${installEngineLabel(r.type)} ${r.version} removed`)
      await refresh()
    } catch (ex: any) {
      pushToast('error', ex.message)
    } finally {
      setMutating('')
    }
  }

  const openExtensions = useCallback(async (r: InstallationRuntime) => {
    setExtFor(r)
    setExts(null)
    if (!org) return
    try {
      const res = await api.get<{ extensions: PhpExtension[]; catalog: ExtCatalogItem[] }>(
        `/v1/organizations/${org.id}/servers/${r.server_id}/runtimes/${r.id}/extensions`)
      setExts(res.extensions ?? [])
      setExtCatalog(res.catalog ?? [])
    } catch (ex: any) {
      setExts([])
      setErr(ex.message)
    }
  }, [org?.id]) // eslint-disable-line react-hooks/exhaustive-deps

  const toggleExtension = async (name: string, current: PhpExtension | undefined) => {
    if (!org || !extFor) return
    const action = current?.status === 'available' ? 'remove' : 'install'
    setExtBusy(name)
    try {
      await api.post(`/v1/organizations/${org.id}/servers/${extFor.server_id}/runtimes/${extFor.id}/extensions`, {
        name,
        action,
        php_version: extFor.type === 'openlitespeed' ? lsphpVersion : undefined,
      })
      const target = extFor
      window.setTimeout(() => {
        if (target) void openExtensions(target)
        void refresh()
      }, 600)
    } catch (ex: any) {
      setErr(ex.message)
    } finally {
      setExtBusy('')
    }
  }

  if (!isAdmin) {
    return (
      <div className="mx-auto max-w-[1400px] px-4 py-6 lg:px-6">
        <h1 className="text-[23px] font-bold tracking-[-.025em] text-ink">Software</h1>
        <Card className="mt-6">
          <EmptyState
            icon={<Package size={22} />}
            title="Software management is administrator-only"
            subtitle="Runtime versions (PHP, Node.js, Python, Go) and web servers (Apache, OpenLiteSpeed) are installed by platform administrators and shared across all sites."
          />
        </Card>
      </div>
    )
  }

  return (
    <div className="mx-auto max-w-[1400px] px-4 py-6 lg:px-6">
      <div className="mb-5 flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-[23px] font-bold leading-[1.25] tracking-[-.025em] text-ink">Software</h1>
          <p className="mt-[5px] max-w-[560px] text-[12px] text-muted">
            {activeJobs.length > 0
              ? `${activeJobs.length} software change${activeJobs.length > 1 ? 's' : ''} in progress — progress updates live in the dock below.`
              : 'Managed runtimes, web servers and PHP extensions — installed once per server, shared safely by all sites.'}
          </p>
        </div>
        <div className="flex items-center gap-2">
          <button className="btn-ghost" onClick={openList}>
            <ListChecks size={14} /> Installations
          </button>
          <Link className="btn-ghost" to="/software/installer">
            <Boxes size={14} /> Catalog installer
          </Link>
          <button className="btn-primary" onClick={openWizard} disabled={eligibleServers.length === 0}>
            <Plus size={14} /> Install software
          </button>
        </div>
      </div>

      {err && (
        <div className="mb-4 rounded-xl border border-[#ffd0d7] bg-danger-soft px-4 py-3 text-[12px] text-danger">{err}</div>
      )}

      {loading && servers.length === 0 ? (
        <Card><SkeletonRows rows={3} /></Card>
      ) : eligibleServers.length === 0 ? (
        <Card>
          <EmptyState
            icon={<ServerIcon size={22} />}
            title="No online servers"
            subtitle="Connect and enroll a server first — software installs on your servers via the agent."
          />
        </Card>
      ) : (
        <div className="space-y-5">
          {eligibleServers.map((s) => {
            const list = runtimes.filter((r) => r.server_id === s.id)
            const serverJobs = jobs.filter((j) => j.server_id === s.id)
            const pendingNew = serverJobs.filter(
              (j) =>
                j.type === 'install_runtime' &&
                (j.status === 'running' || j.status === 'pending') &&
                !list.some((r) => r.type === j.payload?.type && r.version === j.payload?.version),
            )
            const serverActive = serverJobs.filter((j) => j.status === 'running' || j.status === 'pending').length
            return (
              <Card key={s.id} className="overflow-hidden !p-0">
                <div className="mb-0 flex items-center gap-3 border-b border-line px-4 py-3.5">
                  <div className="grid h-[34px] w-[34px] place-items-center rounded-[10px] bg-brand-soft text-brand">
                    <ServerIcon size={16} strokeWidth={1.8} />
                  </div>
                  <div className="min-w-0">
                    <div className="truncate text-[12px] font-bold text-[#243047]">{s.name}</div>
                    <div className="truncate text-[9.5px] text-muted">{s.hostname || s.status}</div>
                  </div>
                  {serverActive > 0 && (
                    <button
                      className="ml-2 flex items-center gap-1 rounded-full bg-brand/10 px-2.5 py-1 text-[10px] font-bold text-brand"
                      onClick={openList}
                    >
                      <Loader2 size={10} className="animate-spin" /> {serverActive} installing
                    </button>
                  )}
                  <button className="icon-btn ml-auto" onClick={() => void refresh()} title="Refresh" aria-label={`Refresh software on ${s.name}`}>
                    <RefreshCw size={13} />
                  </button>
                </div>
                {list.length === 0 && pendingNew.length === 0 ? (
                  <div className="px-4 py-6 text-center text-[11px] text-muted">
                    No runtimes installed yet. Install PHP, Node.js, Apache or OpenLiteSpeed to start hosting.
                  </div>
                ) : (
                  <div className="space-y-2">
                    {list.map((r) => {
                      const live = matchJob(r)
                      return (
                        <div key={r.id} className="border-b border-line px-4 py-3 last:border-b-0">
                          <div className="flex items-center gap-4">
                            <div className="grid h-[30px] w-[30px] flex-none place-items-center rounded-[8px] bg-brand-soft text-[10px] font-extrabold uppercase text-brand">
                              {installEngineLabel(r.type).slice(0, 2)}
                            </div>
                            <div className="min-w-0 flex-1">
                              <div className="flex items-center gap-2.5">
                                <span className="text-[14.5px] font-bold text-ink">
                                  {installEngineLabel(r.type)} {r.version}
                                </span>
                                <StatusBadge status={r.status} />
                              </div>
                              {r.status === 'failed' && r.error_message && (
                                <div className="mt-0.5 truncate text-xs text-danger" title={r.error_message}>{r.error_message}</div>
                              )}
                            </div>
                            {(r.type === 'php' || r.type === 'openlitespeed') && r.status === 'available' && (
                              <button className="btn-ghost !py-1.5 text-[12.5px]" onClick={() => void openExtensions(r)}>
                                <Puzzle size={13} /> Extensions
                              </button>
                            )}
                            {r.status === 'failed' && !live && (
                              <button className="btn-ghost !py-1.5" onClick={() => retry(r)} disabled={mutating === r.id} aria-label={`Retry installing ${installEngineLabel(r.type)} ${r.version}`}>
                                {mutating === r.id ? <Loader2 size={13} className="animate-spin" /> : <RefreshCw size={13} />} Retry
                              </button>
                            )}
                            {r.status === 'available' && (
                              <button
                                className="rounded-lg p-2 text-muted transition hover:border-[#ffd0d7] hover:bg-danger-soft hover:text-danger"
                                onClick={() => remove(r)}
                                disabled={mutating === r.id}
                                title="Remove"
                                aria-label={`Remove ${installEngineLabel(r.type)} ${r.version}`}
                              >
                                {mutating === r.id ? <Loader2 size={15} className="animate-spin" /> : <Trash2 size={15} />}
                              </button>
                            )}
                          </div>
                          {live && (
                            <div className="mt-2.5">
                              <InstallProgressInline job={live} serverName={s.name} onOpen={() => openJob(live)} />
                            </div>
                          )}
                        </div>
                      )
                    })}
                    {pendingNew.map((j) => (
                      <div key={j.id} className="border-b border-line px-4 py-3 last:border-b-0">
                        <div className="flex items-center gap-4">
                          <div className="grid h-[30px] w-[30px] flex-none place-items-center rounded-[8px] bg-surface-2 text-[10px] font-extrabold uppercase text-muted">
                            {installEngineLabel(j.payload?.type).slice(0, 2)}
                          </div>
                          <div className="min-w-0 flex-1">
                            <div className="flex items-center gap-2">
                              <span className="text-[14.5px] font-bold text-ink">
                                {installEngineLabel(j.payload?.type)} {j.payload?.version}
                              </span>
                              <span className="badge-neutral">queued</span>
                            </div>
                          </div>
                        </div>
                        <div className="mt-2.5">
                          <InstallProgressInline job={j} serverName={s.name} onOpen={() => openJob(j)} />
                        </div>
                      </div>
                    ))}
                  </div>
                )}
              </Card>
            )
          })}
        </div>
      )}

      <Modal open={!!extFor} onClose={() => setExtFor(null)} title={(extFor?.type === 'openlitespeed' ? 'OpenLiteSpeed ' : `PHP ${extFor?.version ?? ''} `) + 'Extensions'} width="max-w-lg">
        {extFor?.type === 'openlitespeed' && (
          <Field label="LSPHP version" hint="OpenLiteSpeed extensions are per LSPHP runtime (installed from the LiteSpeed repo).">
            <Select
              value={lsphpVersion}
              onChange={setLsphpVersion}
              options={['8.2', '8.3', '8.4', '8.5'].map((v) => ({ value: v, label: 'LSPHP ' + v }))}
            />
          </Field>
        )}
        {exts === null ? (
          <SkeletonRows rows={5} height="h-9" />
        ) : (
          <div className="max-h-[55vh] space-y-1.5 overflow-y-auto pr-1">
            {extCatalog.map((c) => {
              const cur = exts.find((e) => e.name === c.name)
              const st = cur?.status ?? 'not_installed'
              const busyMe = extBusy === c.name
              return (
                <div key={c.name} className="flex items-center gap-3 rounded-[9px] border border-line px-3.5 py-2.5">
                  <div className="min-w-0 flex-1">
                    <div className="flex items-center gap-2">
                      <span className="text-[13.5px] font-bold text-ink">{c.label}</span>
                      {st === 'available' && <span className="rounded-full bg-emerald-100 px-2 py-0.5 text-[10px] font-bold text-emerald-700">INSTALLED</span>}
                      {st === 'installing' && <Loader2 size={12} className="animate-spin text-brand" />}
                      {st === 'failed' && <span className="rounded-full bg-danger-soft px-2 py-0.5 text-[10px] font-bold text-danger" title={cur?.error_message}>FAILED</span>}
                    </div>
                    {st === 'failed' && cur?.error_message && (
                      <div className="mt-0.5 truncate text-[11.5px] text-danger">{cur.error_message}</div>
                    )}
                  </div>
                  <button
                    className={st === 'available' ? 'btn-ghost !py-1.5 text-[12px]' : 'btn-primary !py-1.5 text-[12px]'}
                    onClick={() => void toggleExtension(c.name, cur)}
                    disabled={busyMe || st === 'installing' || st === 'removing'}
                  >
                    {busyMe || st === 'installing' || st === 'removing' ? '…' : st === 'available' ? 'Remove' : 'Install'}
                  </button>
                </div>
              )
            })}
          </div>
        )}
        <p className="mt-3 flex items-center gap-1.5 text-[11.5px] text-muted">
          <ChevronDown size={12} /> Extensions install from your distro/PPA packages and reload PHP-FPM automatically.
        </p>
      </Modal>
    </div>
  )
}
