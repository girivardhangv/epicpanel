import { useCallback, useEffect, useMemo, useState } from 'react'
import {
  Package, Plus, Trash2, RefreshCw, Loader2, Puzzle, ChevronDown, ListChecks,
} from 'lucide-react'
import { api } from '@epicpanel/core'
import {
  Card, EmptyState, SkeletonRows, StatusBadge, PageTitle,
  InstallProgressInline, useInstallations, installEngineLabel,
} from '@epicpanel/ui'
import type { InstallJob, InstallationRuntime } from '@epicpanel/ui'
import { Modal, Field, Select, ConfirmDialog } from '@epicpanel/forms'
import { pushToast } from '@epicpanel/ui'

interface PhpExtension {
  id: string
  name: string
  status: string
  error_message?: string
}

interface ExtCatalogItem { name: string; label: string }

export function SoftwarePage() {
  const { jobs, servers, runtimes, loading, refresh, openJob, openList, openWizard } = useInstallations()
  const [mutating, setMutating] = useState('')
  const [removeTarget, setRemoveTarget] = useState<InstallationRuntime | null>(null)

  const [extFor, setExtFor] = useState<InstallationRuntime | null>(null)
  const [exts, setExts] = useState<PhpExtension[] | null>(null)
  const [extCatalog, setExtCatalog] = useState<ExtCatalogItem[]>([])
  const [extBusy, setExtBusy] = useState('')
  const [lsphpVersion, setLsphpVersion] = useState('8.3')
  const [globalPHP, setGlobalPHP] = useState<string>('')
  const [globalPHPSaving, setGlobalPHPSaving] = useState(false)

  useEffect(() => {
    void api
      .get<{ global_php_version?: string }>('/v1/settings')
      .then((st) => setGlobalPHP(st.global_php_version ?? ''))
      .catch(() => undefined)
  }, [])

  const eligibleServers = servers.filter((s) => s.status === 'online')
  const activeJobs = useMemo(
    () => jobs.filter((j) => j.status === 'running' || j.status === 'pending'),
    [jobs],
  )
  const hasActiveJobs = activeJobs.length > 0
  const serverOrg = (serverId: string) => servers.find((s) => s.id === serverId)?.organization_id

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
    const orgId = serverOrg(r.server_id)
    if (!orgId) return
    setMutating(r.id)
    try {
      await api.post(`/v1/organizations/${orgId}/servers/${r.server_id}/runtimes`, {
        type: r.type, version: r.version,
      })
      pushToast('success', `${installEngineLabel(r.type)} ${r.version} — retry queued`)
      await refresh()
    } catch (ex: any) {
      pushToast('error', ex.message ?? 'Retry failed')
    } finally {
      setMutating('')
    }
  }

  const remove = async (r: InstallationRuntime) => {
    const orgId = serverOrg(r.server_id)
    if (!orgId) return
    setMutating(r.id)
    try {
      await api.del(`/v1/organizations/${orgId}/servers/${r.server_id}/runtimes/${r.id}`)
      pushToast('success', `${installEngineLabel(r.type)} ${r.version} removed`)
      await refresh()
    } catch (ex: any) {
      pushToast('error', ex.message ?? 'Remove failed')
    } finally {
      setMutating('')
    }
  }

  const openExtensions = useCallback(async (r: InstallationRuntime) => {
    const orgId = serverOrg(r.server_id)
    if (!orgId) return
    setExtFor(r)
    setExts(null)
    try {
      const res = await api.get<{ extensions: PhpExtension[]; catalog: ExtCatalogItem[] }>(
        `/v1/organizations/${orgId}/servers/${r.server_id}/runtimes/${r.id}/extensions`,
      )
      setExts(res.extensions ?? [])
      setExtCatalog(res.catalog ?? [])
    } catch {
      setExts([])
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [servers])

  const toggleExtension = async (name: string, cur: PhpExtension | undefined) => {
    if (!extFor) return
    const orgId = serverOrg(extFor.server_id)
    if (!orgId) return
    const action = cur?.status === 'available' ? 'remove' : 'install'
    setExtBusy(name)
    try {
      await api.post(
        `/v1/organizations/${orgId}/servers/${extFor.server_id}/runtimes/${extFor.id}/extensions`,
        { name, action, php_version: extFor.type === 'openlitespeed' ? lsphpVersion : undefined },
      )
      const target = extFor
      window.setTimeout(() => {
        if (target) void openExtensions(target)
        void refresh()
      }, 600)
    } catch (ex: any) {
      pushToast('error', ex.message ?? 'Extension toggle failed')
    } finally {
      setExtBusy('')
    }
  }

  const saveGlobalPHP = async (version: string) => {
    setGlobalPHPSaving(true)
    try {
      const res = await api.patch<{ dbtools_migrations_queued?: number }>('/v1/settings/global-php', { version })
      setGlobalPHP(version)
      const n = res.dbtools_migrations_queued ?? 0
      pushToast('success', version
        ? `Global PHP set to ${version}${n > 0 ? ` — migrating DB Tools on ${n} server${n > 1 ? 's' : ''}…` : ''}`
        : 'Global PHP set to auto (highest installed)')
      await refresh()
    } catch (ex: any) {
      pushToast('error', ex.message ?? 'Failed to save global PHP')
    } finally {
      setGlobalPHPSaving(false)
    }
  }

  const installedPhpVersions = useMemo(
    () => Array.from(new Set(runtimes.filter((r) => r.type === 'php' && r.status === 'available').map((r) => r.version))).sort(),
    [runtimes],
  )

  return (
    <div className="mx-auto max-w-[1400px] px-4 py-6 lg:px-6">
      <PageTitle
        title="Software"
        subtitle={
          hasActiveJobs
            ? `${activeJobs.length} software change${activeJobs.length > 1 ? 's' : ''} in progress — progress updates live in the dock below.`
            : 'Runtimes, web servers and PHP extensions installed per node.'
        }
        actions={
          <>
            <button className="btn-ghost" onClick={openList}>
              <ListChecks size={14} /> Installations
            </button>
            <button className="btn-primary" onClick={openWizard} disabled={eligibleServers.length === 0}>
              <Plus size={14} /> Install software
            </button>
          </>
        }
      />

      <div className="mb-4 flex flex-wrap items-center gap-2 rounded-xl border border-line bg-surface-2 px-4 py-3 text-[12px]">
        <span className="font-medium">Global PHP (panel tools — DB Tools):</span>
        <select
          className="rounded-lg border border-line bg-surface px-2 py-1"
          value={globalPHP}
          disabled={globalPHPSaving || installedPhpVersions.length === 0}
          onChange={(e) => void saveGlobalPHP(e.target.value)}
        >
          <option value="">Auto (highest installed)</option>
          {installedPhpVersions.map((v) => (
            <option key={v} value={v}>PHP {v}</option>
          ))}
        </select>
        <span className="opacity-60">Applies when DB Tools (re)installs. Extensions are per-version below.</span>
      </div>

      {loading && servers.length === 0 ? (
        <Card><SkeletonRows rows={4} /></Card>
      ) : eligibleServers.length === 0 ? (
        <Card>
          <EmptyState
            icon={<Package size={22} />}
            title="No online servers"
            subtitle="Enroll a server first — software is installed on each server by the agent."
          />
        </Card>
      ) : (
        <div className="space-y-5">
          {eligibleServers.map((s) => {
            const list = runtimes.filter((r) => r.server_id === s.id)
            const serverJobs = jobs.filter((j) => j.server_id === s.id)
            const dbtoolsJobs = serverJobs.filter((j) => j.type === 'install_database_tools')
            const dbtoolsDone = dbtoolsJobs.some((j) => j.status === 'success')
            const dbtoolsActive = dbtoolsJobs.some((j) => j.status === 'running' || j.status === 'pending')
            const dbtoolsRow: InstallationRuntime | null = dbtoolsDone || dbtoolsActive
              ? {
                  id: `dbtools-${s.id}`,
                  server_id: s.id,
                  type: 'dbtools',
                  version: globalPHP ? `php ${globalPHP}` : 'auto',
                  status: dbtoolsActive ? 'installing' : 'available',
                }
              : null
            const shownList = dbtoolsRow ? [...list, dbtoolsRow] : list
            const pendingNew = serverJobs.filter(
              (j) =>
                j.type === 'install_runtime' &&
                (j.status === 'running' || j.status === 'pending') &&
                !list.some((r) => r.type === j.payload?.type && r.version === j.payload?.version),
            )
            const serverActive = serverJobs.filter((j) => j.status === 'running' || j.status === 'pending').length

            return (
              <Card key={s.id} className="overflow-hidden !p-0">
                <div className="flex items-center gap-3 border-b border-line px-4 py-3.5">
                  <div className="grid h-[34px] w-[34px] place-items-center rounded-[10px] bg-brand-soft text-brand">
                    <Package size={16} strokeWidth={1.8} />
                  </div>
                  <div className="min-w-0">
                    <div className="truncate text-[13px] font-bold text-ink">{s.name}</div>
                    <div className="truncate text-[10px] text-muted">{s.hostname || s.status}</div>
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

                {list.length === 0 && pendingNew.length === 0 && !dbtoolsRow ? (
                  <div className="px-4 py-8 text-center text-[11.5px] text-muted">
                    No software installed yet. Click <strong>Install software</strong> to begin.
                  </div>
                ) : (
                  <div className="divide-y divide-line">
                    {shownList.map((r) => {
                      const job = matchJob(r)
                      const isDBTools = r.id.startsWith('dbtools-')
                      return (
                        <div key={r.id} className="px-4 py-3">
                          <div className="flex items-center gap-4">
                            <div className="grid h-[32px] w-[32px] flex-none place-items-center rounded-[8px] bg-brand-soft text-[10px] font-extrabold uppercase text-brand">
                              {installEngineLabel(r.type).slice(0, 2)}
                            </div>
                            <div className="min-w-0 flex-1">
                              <div className="flex flex-wrap items-center gap-2">
                                <span className="text-[14px] font-bold text-ink">
                                  {installEngineLabel(r.type)} {r.version}
                                </span>
                                <StatusBadge status={r.status} />
                              </div>
                              {r.status === 'failed' && !job && r.error_message && (
                                <div className="mt-0.5 truncate text-[11px] text-danger" title={r.error_message}>
                                  {r.error_message}
                                </div>
                              )}
                            </div>
                            <div className="flex items-center gap-1.5">
                              {(r.type === 'php' || r.type === 'openlitespeed') && r.status === 'available' && (
                                <button className="btn-ghost !py-1.5 !text-[12px]" onClick={() => void openExtensions(r)}>
                                  <Puzzle size={13} /> Extensions
                                </button>
                              )}
                              {r.status === 'failed' && !job && (
                                <button className="btn-ghost !py-1.5" onClick={() => void retry(r)} disabled={mutating === r.id}>
                                  {mutating === r.id ? <Loader2 size={13} className="animate-spin" /> : <RefreshCw size={13} />}
                                  {' '}Retry
                                </button>
                              )}
                              {r.status === 'available' && !isDBTools && (
                                <button
                                  className="rounded-lg p-2 text-muted transition hover:bg-danger-soft hover:text-danger"
                                  onClick={() => setRemoveTarget(r)}
                                  disabled={mutating === r.id}
                                  title="Remove"
                                  aria-label={`Remove ${installEngineLabel(r.type)} ${r.version}`}
                                >
                                  {mutating === r.id ? <Loader2 size={15} className="animate-spin" /> : <Trash2 size={15} />}
                                </button>
                              )}
                            </div>
                          </div>
                          {job && (
                            <div className="mt-2.5">
                              <InstallProgressInline job={job} serverName={s.name} onOpen={() => openJob(job)} />
                            </div>
                          )}
                        </div>
                      )
                    })}

                    {pendingNew.map((j) => (
                      <div key={j.id} className="px-4 py-3">
                        <div className="flex items-center gap-4">
                          <div className="grid h-[32px] w-[32px] flex-none place-items-center rounded-[8px] bg-surface-2 text-[10px] font-extrabold uppercase text-muted">
                            {installEngineLabel(j.payload?.type).slice(0, 2)}
                          </div>
                          <div className="min-w-0 flex-1">
                            <div className="flex items-center gap-2">
                              <span className="text-[14px] font-bold text-ink">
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

      <ConfirmDialog
        open={!!removeTarget}
        onClose={() => setRemoveTarget(null)}
        onConfirm={() => {
          if (!removeTarget) return
          void remove(removeTarget)
          setRemoveTarget(null)
        }}
        title="Remove runtime"
        message={removeTarget
          ? `Remove ${installEngineLabel(removeTarget.type)} ${removeTarget.version} from this server? Sites using it must be moved first.`
          : ''}
        confirmLabel="Remove"
      />

      <Modal
        open={!!extFor}
        onClose={() => setExtFor(null)}
        title={(extFor?.type === 'openlitespeed' ? 'OpenLiteSpeed ' : `PHP ${extFor?.version ?? ''} `) + 'Extensions'}
        width="max-w-lg"
      >
        {extFor?.type === 'openlitespeed' && (
          <Field label="LSPHP version" hint="Extensions are per LSPHP runtime.">
            <Select
              value={lsphpVersion}
              onChange={setLsphpVersion}
              options={['8.2', '8.3', '8.4', '8.5'].map((v) => ({ value: v, label: 'LSPHP ' + v }))}
            />
          </Field>
        )}
        {exts === null ? (
          <SkeletonRows rows={5} height="h-9" />
        ) : exts.length === 0 && extCatalog.length === 0 ? (
          <EmptyState icon={<Puzzle size={20} />} title="No extensions found" subtitle="Catalog is empty or server offline." />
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
                      <span className="text-[13px] font-bold text-ink">{c.label}</span>
                      {st === 'available' && (
                        <span className="rounded-full bg-emerald-100 px-2 py-0.5 text-[10px] font-bold text-emerald-700">INSTALLED</span>
                      )}
                      {st === 'installing' && <Loader2 size={12} className="animate-spin text-brand" />}
                      {st === 'failed' && (
                        <span className="rounded-full bg-danger-soft px-2 py-0.5 text-[10px] font-bold text-danger">{cur?.error_message ? 'FAILED' : 'ERROR'}</span>
                      )}
                    </div>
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
          <ChevronDown size={12} /> Extensions install from distro packages and reload PHP-FPM automatically.
        </p>
      </Modal>
    </div>
  )
}
