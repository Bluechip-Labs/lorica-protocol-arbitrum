// ── Config ──────────────────────────────────────────────────────────────────
// Two deployments on the same chain: the LIVE one (real Aave + real Circle USDC) and a
// SANDBOX one (mock Aave + mintable mock USDC) for testing large amounts. Open the page
// normally for live, or with "?net=sandbox" to use the sandbox. Only the addresses differ.
// Base MAINNET chain params (used by the LIVE deployment).
const MAINNET = {
  chainId: 8453,
  chainIdHex: '0x2105',
  chainName: 'Base',
  // Read RPCs in priority order — the app queries the first and fails over to the next if it
  // stalls/errors, so a single provider outage doesn't break the UI. Public Base RPCs for now;
  // once the site is on its own domain, put a domain-allowlisted Alchemy mainnet URL FIRST
  // (the CSP already whitelists base-mainnet.g.alchemy.com). Writes always go through the
  // user's own wallet RPC, never these.
  // Alchemy first (domain-allowlisted to loricaprotocol.com — safe to expose; only works from
  // that origin, falls back to the public RPCs from localhost/other origins). Public Base RPCs
  // are the automatic failovers.
  rpcUrls: ['https://base-mainnet.g.alchemy.com/v2/alch_wyDrmDpDAE9K8ynqlcFpv', 'https://mainnet.base.org', 'https://base-rpc.publicnode.com'],
  explorerUrl: 'https://basescan.org',
}
// Base SEPOLIA chain params (used by the SANDBOX deployment).
const SEPOLIA = {
  chainId: 84532,
  chainIdHex: '0x14A34',
  chainName: 'Base Sepolia',
  rpcUrls: ['https://sepolia.base.org', 'https://base-sepolia-rpc.publicnode.com'],
  explorerUrl: 'https://sepolia.basescan.org',
}
const CONFIGS = {
  // LIVE = Base MAINNET, real Aave + real Circle USDC. Deployed 2026-08-05; admin = 2-of-3 Safe
  // 0xf07EFEBd322D74190D602a547A1d31bf79986f46. All addresses verified on-chain post-deploy.
  live: {
    ...MAINNET,
    sandbox: false,
    addr: {
      usdc:         '0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913',
      registry:     '0x8eF2874696a29a772AFc2858e62328d259F5590C',
      yieldManager: '0xBD1347692e783C5EfcADe056e67b60490606e027',
      core:         '0x983FF7291Ac9Dd9898E6702F2F0E19dcA05e5326',
      claimsEngine: '0x181C591272B6d4de61dE48342B7d02b167eAb8E3',
    }
  },
  // SANDBOX = Base SEPOLIA, mock Aave + mintable mock USDC for large-amount testing. ?net=sandbox
  sandbox: {
    ...SEPOLIA,
    sandbox: true,
    addr: {
      usdc:         '0x8c77dB83F4d218f18188c4AD1B90e3F3B97184d7', // mock, mintable
      registry:     '0x1A72371ec5c5460cB9181Bf613Bd547aEF3fb82E',
      yieldManager: '0xD0C1D13E5214D87c96FdA7E1BE306e44fd99b1C0',
      core:         '0x24dB54D0d1D0a17e85c717c7D6732C052cdCAf6a',
      claimsEngine: '0x479bc896d628C716A58778180Bf55cdcB5d6AEEc',
    }
  }
}
const CONFIG = new URLSearchParams(location.search).get('net') === 'sandbox'
  ? CONFIGS.sandbox : CONFIGS.live

// ── ABIs (minimal) ──────────────────────────────────────────────────────────
const ABI = {
  erc20: [
    'function balanceOf(address) view returns (uint256)',
    'function allowance(address,address) view returns (uint256)',
    'function approve(address,uint256) returns (bool)',
    'function mint(address,uint256)', // sandbox mock USDC only
  ],
  registry: [
    'function isFounder(address) view returns (bool)',
    'function founderCount() view returns (uint256)',
    'function totalDeposited() view returns (uint256)',
    'function getPosition(address) view returns (tuple(address asset, uint256 principal, uint256 depositTimestamp, uint8 ringTier, bool active, bool hasClaimed))',
    'function isWithdrawable(address) view returns (bool)',
    'function isEligibleForClaim(address) view returns (bool)',
  ],
  yieldManager: [
    'function checkpoint(address user)',
    'function premiumReserve(address) view returns (uint256)',
  ],
  core: [
    'function deposit(address asset, uint256 amount)',
    'function topUp(address asset, uint256 amount)',
    'function withdraw()',
  ],
  claimsEngine: [
    'function reportDepeg(address asset)',
    'function confirmDepeg(uint256 eventId)',
    'function submitClaim(uint256 eventId)',
    'function currentEventId() view returns (uint256)',
    'function getDepegEvent(uint256) view returns (tuple(address asset, uint256 reportedAt, uint256 confirmedAt, int256 priceAtReport, int256 priceAtConfirmation, bool active, bool resolved))',
    'function lastClaimedEventId(address) view returns (uint256)',
  ],
}

// ── State ───────────────────────────────────────────────────────────────────
let provider, signer, account
let contracts = {}              // signer-connected — used for WRITES (txs) via MetaMask
let reads = {}                  // JsonRpcProvider-connected — used for READS (view calls)
let positionActive = false      // whether the connected wallet has an active position
let currentPrincipal = null     // BigNumber principal of the active position (for top-up max)
let txInFlight = false           // hard lock: prevents overlapping transaction submissions

// Guards against a second transaction being submitted while one is still in flight. Returns
// false (and warns) if a tx is already running. Prevents duplicate-submission reverts such as
// a double deposit hitting "position already active".
function lockTx() {
  if (txInFlight) {
    toast('A transaction is already in progress — please wait for it to finish.', 'warn')
    return false
  }
  txInFlight = true
  return true
}

// Wait until the read RPC has also seen the just-mined tx, so a refresh can't render stale
// state (which is what tempts a user into a duplicate submission). Best-effort; never throws.
async function syncReads(txHash) {
  try { await reads.registry.provider.waitForTransaction(txHash, 1, 20000) } catch (_) {}
}

// ── Wallet ──────────────────────────────────────────────────────────────────
async function connectWallet() {
  if (!window.ethereum) {
    toast('No wallet detected — see the setup steps.', 'error')
    showWalletHelp()
    return
  }
  try {
    provider = new ethers.providers.Web3Provider(window.ethereum)
    const accounts = await provider.send('eth_requestAccounts', [])
    account = accounts[0]

    // Check network
    const net = await provider.getNetwork()
    if (net.chainId !== CONFIG.chainId) {
      toast('Switching to ' + CONFIG.chainName + '...', 'info')
      try {
        await window.ethereum.request({
          method: 'wallet_switchEthereumChain',
          params: [{ chainId: CONFIG.chainIdHex }]
        })
      } catch (e) {
        if (e.code === 4902) {
          await window.ethereum.request({
            method: 'wallet_addEthereumChain',
            params: [{
              chainId: CONFIG.chainIdHex,
              chainName: CONFIG.chainName,
              rpcUrls: CONFIG.rpcUrls,
              nativeCurrency: { name: 'ETH', symbol: 'ETH', decimals: 18 },
              blockExplorerUrls: [CONFIG.explorerUrl],
            }]
          })
        }
      }
      provider = new ethers.providers.Web3Provider(window.ethereum)
    }

    signer = provider.getSigner()
    initContracts()
    onConnected()

    window.ethereum.on('accountsChanged', (a) => { account = a[0]; refreshAll() })
    window.ethereum.on('chainChanged', () => window.location.reload())
  } catch (e) {
    toast('Connection failed: ' + (e.message || e), 'error')
  }
}

// Builds the read provider from CONFIG.rpcUrls. With multiple URLs it returns a
// FallbackProvider (quorum 1: the first provider to answer wins, others are tried on
// stall/error in priority order). Each is a StaticJsonRpcProvider pinned to the chainId so
// there are no extra eth_chainId probes.
function buildReadProvider() {
  // The domain-allowlisted Alchemy URL only answers from the allowlisted origin. From any other
  // origin it returns an "origin not on whitelist" error that ethers misreads as a CALL_EXCEPTION
  // (a revert). FallbackProvider treats a revert as an authoritative on-chain result and does NOT
  // fail over — so a domain-locked key sitting first would poison every read off-domain. Fix:
  // include Alchemy only when the page is actually served from the allowlisted host; on localhost
  // and preview URLs (*.workers.dev / *.pages.dev) fall back to the public RPCs. On the real
  // domain, genuine Alchemy outages surface as network/5xx/429 errors (NOT CALL_EXCEPTION), which
  // FallbackProvider does fail over, so redundancy still holds in production.
  const onAllowlistedHost = /(^|\.)loricaprotocol\.com$/i.test(location.hostname)
  const urls = CONFIG.rpcUrls.filter(u => onAllowlistedHost || !u.includes('alchemy.com'))
  const cfgs = urls.map((url, i) => ({
    provider: new ethers.providers.StaticJsonRpcProvider(url, CONFIG.chainId),
    priority: i + 1,
    stallTimeout: 2500,
    weight: 1,
  }))
  return cfgs.length > 1 ? new ethers.providers.FallbackProvider(cfgs, 1) : cfgs[0].provider
}

function initContracts() {
  // Writes go through MetaMask's injected provider (the signer).
  contracts.usdc         = new ethers.Contract(CONFIG.addr.usdc,         ABI.erc20,        signer)
  contracts.registry     = new ethers.Contract(CONFIG.addr.registry,     ABI.registry,     signer)
  contracts.yieldManager = new ethers.Contract(CONFIG.addr.yieldManager, ABI.yieldManager, signer)
  contracts.core         = new ethers.Contract(CONFIG.addr.core,         ABI.core,         signer)
  contracts.claimsEngine = new ethers.Contract(CONFIG.addr.claimsEngine, ABI.claimsEngine, signer)

  // Reads go through a dedicated RPC provider (not MetaMask, whose injected provider can get
  // stuck with -32603 errors). Multiple RPCs are wrapped in a FallbackProvider so reads fail
  // over automatically if the primary stalls or errors.
  const readProvider = buildReadProvider()
  reads.usdc         = new ethers.Contract(CONFIG.addr.usdc,         ABI.erc20,        readProvider)
  reads.registry     = new ethers.Contract(CONFIG.addr.registry,     ABI.registry,     readProvider)
  reads.yieldManager = new ethers.Contract(CONFIG.addr.yieldManager, ABI.yieldManager, readProvider)
  reads.core         = new ethers.Contract(CONFIG.addr.core,         ABI.core,         readProvider)
  reads.claimsEngine = new ethers.Contract(CONFIG.addr.claimsEngine, ABI.claimsEngine, readProvider)
}

async function onConnected() {
  showView('app')
  document.getElementById('connect-prompt').style.display = 'none'
  document.getElementById('app-content').style.display = 'block'
  document.getElementById('wallet-btn').textContent = shortAddr(account)
  document.getElementById('wallet-btn').classList.add('connected')
  document.getElementById('wallet-address').textContent = ''
  await refreshAll()
  startAutoRefresh()
}

// ── Refresh ──────────────────────────────────────────────────────────────────
async function refreshAll() {
  try {
    const isFounder = await reads.registry.isFounder(account)
    if (!isFounder) {
      document.getElementById('not-founder-msg').style.display = 'block'
      document.getElementById('founder-content').style.display = 'none'
      document.getElementById('not-founder-addr').textContent = shortAddr(account)
      return
    }
    document.getElementById('not-founder-msg').style.display = 'none'
    document.getElementById('founder-content').style.display = 'block'

    await Promise.all([
      refreshBalances(),
      refreshPosition(),
      refreshProtocolStats(),
      refreshDepegEvents(),
    ])
  } catch (e) {
    toast('Error loading data: ' + (e.message || e), 'error')
  }
}

async function refreshBalances() {
  const bal = await reads.usdc.balanceOf(account)
  document.getElementById('stat-usdc').textContent = '$' + fmt6(bal)

  const pos = await reads.registry.getPosition(account)
  if (pos.active) {
    const reserve = await reads.yieldManager.premiumReserve(account)
    document.getElementById('stat-reserve').textContent = '$' + fmt6(reserve)
  } else {
    document.getElementById('stat-reserve').textContent = '$0.00'
  }
}

async function refreshPosition() {
  const pos = await reads.registry.getPosition(account)
  const canWithdraw = await reads.registry.isWithdrawable(account)
  const canClaim    = await reads.registry.isEligibleForClaim(account)

  if (pos.active) {
    document.getElementById('stat-principal').textContent = '$' + fmt6(pos.principal)
    document.getElementById('stat-ring').textContent = 'Ring ' + pos.ringTier + ' position'

    const depositDate = new Date(pos.depositTimestamp.toNumber() * 1000)
    const withdrawDate = new Date((pos.depositTimestamp.toNumber() + 30 * 86400) * 1000)
    const claimDate   = new Date((pos.depositTimestamp.toNumber() + 90 * 86400) * 1000)

    document.getElementById('ps-active').innerHTML = '<span class="ok">Yes</span>'
    document.getElementById('ps-ring').innerHTML = ringBadge(pos.ringTier)
    document.getElementById('ps-deposited').textContent = '$' + fmt6(pos.principal)
    document.getElementById('ps-date').textContent = depositDate.toLocaleDateString()
    document.getElementById('ps-withdraw-date').textContent = withdrawDate.toLocaleDateString()
    document.getElementById('ps-can-withdraw').innerHTML = canWithdraw
      ? '<span class="ok">Yes ✓</span>'
      : '<span class="warn">Not yet</span>'
    document.getElementById('ps-claim-date').textContent = claimDate.toLocaleDateString()
    document.getElementById('ps-can-claim').innerHTML = canClaim
      ? '<span class="ok">Yes ✓</span>'
      : '<span class="warn">Not yet (90-day wait)</span>'

    document.getElementById('withdraw-btn').disabled = !canWithdraw

    // Active position → the Deposit panel becomes a Top-Up panel. A top-up adds to this
    // same position; the ring tier is recomputed from the new total and the deposit clock
    // is weighted-averaged (a large top-up delays eligibility, a small one barely moves it).
    currentPrincipal = pos.principal
    positionActive = true
    document.getElementById('deposit-section-title').textContent = 'Top Up Position'
    const dbtn = document.getElementById('deposit-btn')
    dbtn.textContent = 'Top Up Position'
    dbtn.disabled = false
    dbtn.onclick = doTopUp
    document.getElementById('deposit-amount').disabled = false
    document.getElementById('deposit-amount').placeholder = 'add more USDC'
    document.getElementById('deposit-info').innerHTML =
      'Adds to your existing Ring ' + pos.ringTier + ' position. Top-up uses two transactions ' +
      '(<strong>Approve</strong> then <strong>Top Up</strong>) and re-weights your 30-day / 90-day clock ' +
      'by amount. Max total per position is $15,000.'
  } else {
    currentPrincipal = null
    positionActive = false
    document.getElementById('deposit-section-title').textContent = 'Deposit'
    const dbtn = document.getElementById('deposit-btn')
    dbtn.textContent = 'Deposit USDC'
    dbtn.disabled = false
    dbtn.onclick = doDeposit
    document.getElementById('deposit-amount').disabled = false
    document.getElementById('deposit-amount').placeholder = 'e.g. 1000'
    document.getElementById('deposit-info').innerHTML =
      'First deposit requires two transactions: <strong>Approve</strong> then <strong>Deposit</strong>. MetaMask will prompt for each.'
    document.getElementById('stat-principal').textContent = '$0'
    document.getElementById('stat-ring').textContent = 'No active position'
    document.getElementById('ps-active').innerHTML = '<span class="bad">No</span>'
    document.getElementById('ps-ring').textContent = '—'
    document.getElementById('ps-deposited').textContent = '—'
    document.getElementById('ps-date').textContent = '—'
    document.getElementById('ps-withdraw-date').textContent = '—'
    document.getElementById('ps-can-withdraw').textContent = '—'
    document.getElementById('ps-claim-date').textContent = '—'
    document.getElementById('ps-can-claim').textContent = '—'
    document.getElementById('withdraw-btn').disabled = true
  }
}

async function refreshProtocolStats() {
  const [total, founders, eventId] = await Promise.all([
    reads.registry.totalDeposited(),
    reads.registry.founderCount(),
    reads.claimsEngine.currentEventId(),
  ])
  document.getElementById('proto-total').textContent = '$' + fmt6(total)
  document.getElementById('proto-founders').textContent = founders.toString()
  document.getElementById('proto-event-id').textContent = eventId.toString()
}

async function refreshDepegEvents() {
  const eventId = await reads.claimsEngine.currentEventId()
  const container = document.getElementById('depeg-events-list')

  if (eventId.toNumber() === 0) {
    container.innerHTML = '<div style="color:var(--muted);font-size:13px;">No depeg events reported yet.</div>'
    document.getElementById('proto-events').textContent = '0'
    return
  }

  let activeCount = 0
  let html = ''
  for (let i = eventId.toNumber(); i >= Math.max(1, eventId.toNumber() - 4); i--) {
    const ev = await reads.claimsEngine.getDepegEvent(i)
    if (ev.active) activeCount++
    html += renderEvent(i, ev)
  }

  document.getElementById('proto-events').textContent = activeCount.toString()
  container.innerHTML = html || '<div style="color:var(--muted);font-size:13px;">No recent events.</div>'
}

function renderEvent(id, ev) {
  if (ev.reportedAt.toNumber() === 0) return ''
  const isActive   = ev.active
  const isResolved = ev.resolved
  const isPending  = !isActive && !isResolved

  let statusHtml = isPending
    ? '<span class="warn">Pending (awaiting 24h confirmation)</span>'
    : isActive
    ? '<span class="bad">ACTIVE — Claims open</span>'
    : '<span class="ok">Resolved</span>'

  const price = isActive
    ? (ev.priceAtConfirmation.toNumber() / 1e8).toFixed(4)
    : (ev.priceAtReport.toNumber() / 1e8).toFixed(4)

  return `
    <div class="event-card ${isActive ? 'confirmed' : ''}">
      <div class="event-header">
        <span class="event-title">Event #${id} — USDC</span>
        ${statusHtml}
      </div>
      <div style="font-size:12px;color:var(--muted);">
        Reported: ${new Date(ev.reportedAt.toNumber()*1000).toLocaleString()} &nbsp;|&nbsp;
        Price: $${price} &nbsp;|&nbsp;
        ${isActive ? `Confirmed: ${new Date(ev.confirmedAt.toNumber()*1000).toLocaleString()}` : ''}
      </div>
      ${isActive ? `
        <div style="margin-top:10px;">
          <button class="btn btn-primary" data-action="doSubmitClaim" data-claim-id="${id}" style="font-size:12px;padding:6px 14px;">
            Submit Claim for Event #${id}
          </button>
        </div>` : ''}
    </div>`
}

// ── Actions ──────────────────────────────────────────────────────────────────
async function doDeposit() {
  const amountStr = document.getElementById('deposit-amount').value.trim()
  if (!amountStr || isNaN(amountStr) || Number(amountStr) <= 0) {
    toast('Enter a valid USDC amount.', 'warn')
    return
  }
  const amount = ethers.utils.parseUnits(amountStr, 6)

  if (!lockTx()) return
  setBusy('deposit-btn', true)
  try {
    // Check and set allowance
    const allowance = await reads.usdc.allowance(account, CONFIG.addr.core)
    if (allowance.lt(amount)) {
      toast('Step 1/2: Approving USDC spend...', 'info')
      const approveTx = await contracts.usdc.approve(CONFIG.addr.core, ethers.constants.MaxUint256)
      await approveTx.wait()
      log('Approved USDC for Core', approveTx.hash)
      toast('Approved. Now depositing...', 'info')
    }

    toast('Step 2/2: Depositing USDC...', 'info')
    const tx = await contracts.core.deposit(CONFIG.addr.usdc, amount)
    await tx.wait()
    log(`Deposited $${amountStr} USDC`, tx.hash)
    toast(`Deposited $${amountStr} USDC successfully!`, 'ok')
    document.getElementById('deposit-amount').value = ''
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
    setBusy('deposit-btn', false)
  }
}

async function doTopUp() {
  const amountStr = document.getElementById('deposit-amount').value.trim()
  if (!amountStr || isNaN(amountStr) || Number(amountStr) <= 0) {
    toast('Enter a valid USDC amount.', 'warn')
    return
  }
  const amount = ethers.utils.parseUnits(amountStr, 6)

  // Client-side guard against the $15,000 per-position cap (contract also enforces).
  if (currentPrincipal && currentPrincipal.add(amount).gt(ethers.utils.parseUnits('15000', 6))) {
    const room = ethers.utils.formatUnits(ethers.utils.parseUnits('15000', 6).sub(currentPrincipal), 6)
    toast(`Top-up exceeds the $15,000 position cap. Room left: $${room}.`, 'warn')
    return
  }

  if (!lockTx()) return
  setBusy('deposit-btn', true)
  try {
    const allowance = await reads.usdc.allowance(account, CONFIG.addr.core)
    if (allowance.lt(amount)) {
      toast('Step 1/2: Approving USDC spend...', 'info')
      const approveTx = await contracts.usdc.approve(CONFIG.addr.core, ethers.constants.MaxUint256)
      await approveTx.wait()
      log('Approved USDC for Core', approveTx.hash)
      toast('Approved. Now topping up...', 'info')
    }

    toast('Step 2/2: Topping up position...', 'info')
    const tx = await contracts.core.topUp(CONFIG.addr.usdc, amount)
    await tx.wait()
    log(`Topped up $${amountStr} USDC`, tx.hash)
    toast(`Topped up $${amountStr} USDC successfully!`, 'ok')
    document.getElementById('deposit-amount').value = ''
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
    setBusy('deposit-btn', false)
  }
}

async function doWithdraw() {
  if (!lockTx()) return
  setBusy('withdraw-btn', true)
  try {
    toast('Withdrawing position...', 'info')
    const tx = await contracts.core.withdraw()
    await tx.wait()
    log('Withdrew position', tx.hash)
    toast('Withdrawal successful!', 'ok')
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
    setBusy('withdraw-btn', false)
  }
}

async function doCheckpoint() {
  if (!lockTx()) return
  setBusy('checkpoint-btn', true)
  try {
    // Snapshot the premium reserve before the checkpoint so we can show what this run credited.
    let before
    try { before = await reads.yieldManager.premiumReserve(account) } catch (_) { before = null }

    toast('Running yield checkpoint...', 'info')
    const tx = await contracts.yieldManager.checkpoint(account)
    await tx.wait()
    log('Ran yield checkpoint', tx.hash)

    // The checkpoint transaction has succeeded. Everything below is display-only, so any
    // read hiccup or RPC lag must NEVER surface as an error — it is wrapped separately.
    try {
      let after = await reads.yieldManager.premiumReserve(account)
      // The read RPC may lag a block behind the just-mined tx; retry once if unchanged.
      if (before !== null && after.eq(before)) {
        await new Promise(r => setTimeout(r, 1500))
        after = await reads.yieldManager.premiumReserve(account)
      }
      const credited = before !== null ? after.sub(before) : ethers.BigNumber.from(0)
      document.getElementById('cp-credited').textContent =
        (credited.gt(0) ? '+$' : '$') + fmtYield(credited)
      document.getElementById('cp-total').textContent = '$' + fmtYield(after)
      document.getElementById('checkpoint-result').style.display = 'block'
      toast(credited.gt(0)
        ? `Checkpoint complete — credited $${fmtYield(credited)} to your reserve.`
        : 'Checkpoint complete — no new yield since last checkpoint.', 'ok')
    } catch (_) {
      toast('Checkpoint complete — premium reserve updated.', 'ok')
    }

    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
    setBusy('checkpoint-btn', false)
  }
}

async function doReportDepeg() {
  if (!lockTx()) return
  try {
    toast('Reporting USDC depeg...', 'info')
    const tx = await contracts.claimsEngine.reportDepeg(CONFIG.addr.usdc)
    await tx.wait()
    log('Reported USDC depeg', tx.hash)
    toast('Depeg reported. Event created — confirm after 24h.', 'ok')
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
  }
}

async function doConfirmDepeg() {
  const idStr = document.getElementById('confirm-event-id').value.trim()
  if (!idStr || isNaN(idStr)) { toast('Enter an event ID.', 'warn'); return }
  if (!lockTx()) return
  try {
    toast(`Confirming depeg event #${idStr}...`, 'info')
    const tx = await contracts.claimsEngine.confirmDepeg(Number(idStr))
    await tx.wait()
    log(`Confirmed depeg event #${idStr}`, tx.hash)
    toast(`Event #${idStr} confirmed.`, 'ok')
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
  }
}

async function doSubmitClaim(eventId) {
  const id = eventId ?? Number(document.getElementById('confirm-event-id').value.trim())
  if (!id) { toast('Enter an event ID or click the claim button on an event.', 'warn'); return }
  if (!lockTx()) return
  try {
    toast(`Submitting claim for event #${id}...`, 'info')
    const tx = await contracts.claimsEngine.submitClaim(id)
    await tx.wait()
    log(`Submitted claim for event #${id}`, tx.hash)
    toast('Claim submitted successfully!', 'ok')
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
  }
}

async function doMintSandbox() {
  if (!CONFIG.sandbox) return
  if (!lockTx()) return
  setBusy('mint-sandbox-btn', true)
  try {
    toast('Minting 50,000 test USDC...', 'info')
    const tx = await contracts.usdc.mint(account, ethers.utils.parseUnits('50000', 6))
    await tx.wait()
    log('Minted 50,000 sandbox USDC', tx.hash)
    toast('Minted 50,000 test USDC to your wallet.', 'ok')
    await syncReads(tx.hash)
    await refreshAll()
  } catch (e) {
    toast(parseErr(e), 'error')
  } finally {
    txInFlight = false
    setBusy('mint-sandbox-btn', false)
  }
}

function setMaxDeposit() {
  const bal = document.getElementById('stat-usdc').textContent
  const num = parseFloat(bal.replace('$','').replace(/,/g,''))
  if (isNaN(num)) return
  // Per-position cap is $15,000. When topping up, the remaining room is 15000 - principal.
  let roomToCap = 15000
  if (positionActive && currentPrincipal) {
    roomToCap = 15000 - parseFloat(ethers.utils.formatUnits(currentPrincipal, 6))
  }
  const capped = Math.max(0, Math.min(num, roomToCap))
  document.getElementById('deposit-amount').value = Math.floor(capped)
}

// ── Helpers ──────────────────────────────────────────────────────────────────
function fmt6(bn) {
  return parseFloat(ethers.utils.formatUnits(bn, 6)).toLocaleString('en-US', {
    minimumFractionDigits: 2, maximumFractionDigits: 2
  })
}

// Like fmt6 but keeps up to 6 decimals so sub-cent yields (common on testnet) are visible.
function fmtYield(bn) {
  return parseFloat(ethers.utils.formatUnits(bn, 6)).toLocaleString('en-US', {
    minimumFractionDigits: 2, maximumFractionDigits: 6
  })
}

function shortAddr(a) {
  return a ? a.slice(0,6) + '...' + a.slice(-4) : ''
}

function ringBadge(tier) {
  return `<span class="ring-badge ring-${tier}">Ring ${tier}</span>`
}

function setBusy(btnId, busy) {
  const btn = document.getElementById(btnId)
  if (!btn) return
  btn.disabled = busy
  if (busy) {
    btn._orig = btn.innerHTML
    btn.innerHTML = '<span class="spinner"></span> Working...'
  } else {
    btn.innerHTML = btn._orig || btn.innerHTML
  }
}

function parseErr(e) {
  // User rejected the MetaMask prompt.
  if (e?.code === 4001 || e?.code === 'ACTION_REJECTED') return 'Transaction rejected in wallet.'

  // Dig for the deepest message ethers/MetaMask nests the real reason in.
  const msg = e?.reason
    || e?.error?.data?.message
    || e?.error?.message
    || e?.data?.message
    || e?.message
    || String(e)

  // A clean contract revert reason ("execution reverted: CE: already claimed ...").
  const revert = msg.match(/execution reverted:?\s*(.+?)(?:"|$)/i)
  if (revert && revert[1] && !/^-?\d+$/.test(revert[1].trim())) return revert[1].trim()

  // Solidity panic codes (e.g. 0x11 overflow, 0x32 out-of-bounds) — decode the common ones.
  const panic = msg.match(/panic code (0x[0-9a-f]+)/i)
  if (panic) {
    const codes = { '0x01': 'assertion failed', '0x11': 'arithmetic overflow/underflow',
      '0x12': 'division by zero', '0x32': 'array out-of-bounds' }
    return 'Contract panic: ' + (codes[panic[1].toLowerCase()] || panic[1])
  }

  // MetaMask's injected provider got stuck — the actionable fix is a reconnect/reload.
  if (e?.code === -32603 || e?.code === -32000 || /internal json-rpc|json-rpc error/i.test(msg)) {
    return 'Wallet connection hiccup — please refresh the page and try again.'
  }

  // A bare "execution reverted" (no reason string) or a gas-estimation failure is almost always
  // transient — the RPC's gas estimation raced with very recent state, common right after another
  // deposit/top-up landed in the same block. A specific contract reason, if there was one, was
  // already returned above, so reaching here means there was none.
  if (/execution reverted|cannot estimate gas|gas required exceeds/i.test(msg)) {
    return 'The network was busy and rejected the transaction. Please wait 30–60 seconds and try again.'
  }

  return msg.slice(0, 140)
}

function toast(msg, type = 'info') {
  const el = document.createElement('div')
  el.className = `toast ${type}`
  el.textContent = msg
  document.getElementById('toast-container').appendChild(el)
  setTimeout(() => el.remove(), type === 'error' ? 6000 : 4000)
}

// Shown when no injected wallet is found. The install/connect steps are too long for a toast,
// so they go in a dismissible modal built on demand (no markup needed in the page).
function showWalletHelp() {
  if (document.getElementById('wallet-help-overlay')) return  // don't stack duplicates
  const overlay = document.createElement('div')
  overlay.id = 'wallet-help-overlay'
  overlay.style.cssText = 'position:fixed;inset:0;background:rgba(0,0,0,.65);display:flex;align-items:center;justify-content:center;z-index:9999;padding:20px;'
  const box = document.createElement('div')
  box.style.cssText = 'background:var(--surface,#0f172a);border:1px solid var(--border,#1f2937);border-radius:14px;max-width:440px;width:100%;padding:24px;box-shadow:0 20px 60px rgba(0,0,0,.55);'
  box.innerHTML =
    '<div style="font-size:18px;font-weight:700;margin-bottom:10px;">No wallet detected</div>' +
    '<div style="font-size:13px;color:var(--muted,#9ca3af);line-height:1.6;">' +
      'Lorica is a Web3 app — you connect through a self-custody wallet, so you always keep ' +
      'control of your own funds. To get set up:' +
      '<ol style="margin:12px 0 0 18px;padding:0;display:flex;flex-direction:column;gap:8px;">' +
        '<li>Install a browser wallet extension — ' +
          '<a href="https://metamask.io/download/" target="_blank" rel="noopener noreferrer" style="color:var(--accent,#3b82f6);">MetaMask</a>, ' +
          '<a href="https://www.coinbase.com/wallet/downloads" target="_blank" rel="noopener noreferrer" style="color:var(--accent,#3b82f6);">Coinbase Wallet</a>, or ' +
          '<a href="https://rabby.io/" target="_blank" rel="noopener noreferrer" style="color:var(--accent,#3b82f6);">Rabby</a>.</li>' +
        '<li>Create or import a wallet. When you connect, Lorica will prompt you to add/switch to the <strong>Base</strong> network automatically.</li>' +
        '<li><strong>Refresh this page</strong>, then click <strong>Connect Wallet</strong> again.</li>' +
      '</ol>' +
      '<div style="margin-top:12px;">On a phone? Open this page inside your wallet app\'s built-in browser (e.g. MetaMask &rarr; the browser tab), not Safari or Chrome.</div>' +
    '</div>' +
    '<button id="wallet-help-close" style="margin-top:18px;width:100%;padding:10px;border:none;border-radius:9px;background:var(--accent,#3b82f6);color:#fff;font-weight:600;font-size:14px;cursor:pointer;">Got it</button>'
  overlay.appendChild(box)
  document.body.appendChild(overlay)
  const close = () => overlay.remove()
  document.getElementById('wallet-help-close').addEventListener('click', close)
  overlay.addEventListener('click', (e) => { if (e.target === overlay) close() })  // click backdrop to dismiss
}

function log(msg, txHash) {
  const container = document.getElementById('activity-log')
  const first = container.querySelector('.log-entry')
  if (first && first.textContent.includes('Actions you take')) first.remove()

  const el = document.createElement('div')
  el.className = 'log-entry'
  const time = new Date().toLocaleTimeString()
  el.innerHTML = txHash
    ? `[${time}] ${msg} — <a href="${CONFIG.explorerUrl}/tx/${txHash}" target="_blank">view tx ↗</a>`
    : `[${time}] ${msg}`
  container.insertBefore(el, container.firstChild)
}

// Auto-connect if already authorized
function applyNetworkUI() {
  const faucet = document.getElementById('faucet-note')
  if (CONFIG.sandbox) {
    document.getElementById('sandbox-banner').style.display = 'block'
    document.getElementById('network-label').textContent = 'Base Sepolia · Sandbox'
    document.title = 'Lorica Protocol — SANDBOX'
    document.getElementById('contracts-net-label').textContent = '(sandbox)'
    if (faucet) faucet.innerHTML = 'Sandbox uses mintable mock USDC on Base Sepolia — use the "Mint 50,000 test USDC" button above after connecting.'
  } else {
    document.getElementById('network-label').textContent = 'Base'
  }
  renderContractAddresses()
}

// Renders the active config's contract addresses with explorer links so users can verify
// them. Reads straight from CONFIG.addr, so live vs sandbox always shows the right set.
function renderContractAddresses() {
  const labels = {
    core: 'Core', registry: 'Registry', yieldManager: 'Yield Manager',
    claimsEngine: 'Claims Engine', usdc: CONFIG.sandbox ? 'Mock USDC' : 'USDC',
  }
  const html = Object.keys(labels).filter(k => CONFIG.addr[k]).map(k => {
    const a = CONFIG.addr[k]
    return `<div style="display:flex;justify-content:space-between;gap:10px;padding:6px 10px;background:var(--surface);border:1px solid var(--border);border-radius:8px;">
      <span style="color:var(--muted);">${labels[k]}</span>
      <a href="${CONFIG.explorerUrl}/address/${a}" target="_blank" rel="noopener noreferrer"
         style="font-family:monospace;color:var(--accent);text-decoration:none;">${shortAddr(a)} ↗</a>
    </div>`
  }).join('')
  // Render into both the dashboard footer and the About/Verify section (either may be absent).
  ;['contract-list', 'about-contract-list'].forEach(id => {
    const el = document.getElementById(id)
    if (el) el.innerHTML = html
  })
}

// Button actions are wired here via event delegation (data-action attributes) rather than inline
// onclick handlers, so the CSP can drop 'unsafe-inline' from script-src. One document-level
// listener also covers dynamically rendered buttons (e.g. the per-event claim button carries
// data-claim-id). Called from the load handler, after every action function is defined.
function wireActions() {
  const ACTIONS = { connectWallet, doMintSandbox, setMaxDeposit, doDeposit, doWithdraw,
    doCheckpoint, doReportDepeg, doConfirmDepeg, doSubmitClaim }
  document.addEventListener('click', (e) => {
    const actEl = e.target.closest('[data-action]')
    if (actEl) {
      const fn = ACTIONS[actEl.dataset.action]
      if (typeof fn !== 'function') return
      if (actEl.dataset.claimId != null) fn(Number(actEl.dataset.claimId))
      else fn()
      return
    }
    const viewEl = e.target.closest('[data-view]')
    if (viewEl) showView(viewEl.dataset.view)
  })
}

// Toggles between the explainer/landing ('about') and the app dashboard ('app'). Serves as the
// pre-connect landing and is reachable anytime from the header nav.
function showView(v) {
  const about = document.getElementById('about-view')
  const app = document.getElementById('main-content')
  const showAbout = v === 'about'
  if (about) about.style.display = showAbout ? 'block' : 'none'
  if (app) app.style.display = showAbout ? 'none' : 'block'
  document.querySelectorAll('.nav-link').forEach(a => a.classList.toggle('active', a.dataset.view === v))
  // On the landing, show Connect until a wallet is connected, then swap to a Dashboard link.
  const cBtn = document.getElementById('about-connect-btn')
  const dBtn = document.getElementById('about-dash-btn')
  if (cBtn) cBtn.style.display = account ? 'none' : ''
  if (dBtn) dBtn.style.display = account ? '' : 'none'
  window.scrollTo(0, 0)
}

window.addEventListener('load', async () => {
  wireActions()
  applyNetworkUI()
  showView('about')            // explainer is the default landing; auto-connect switches to the app
  if (window.ethereum) {
    const accounts = await window.ethereum.request({ method: 'eth_accounts' })
    if (accounts.length > 0) {
      connectWallet()
    }
  }
})

// Auto-refresh every 15 seconds when connected
let refreshTimer = null

function startAutoRefresh() {
  if (refreshTimer) return
  refreshTimer = setInterval(async () => {
    if (account && contracts.registry) {
      try { await refreshAll() } catch (_) {}
    }
  }, 15000)
}

function stopAutoRefresh() {
  if (refreshTimer) { clearInterval(refreshTimer); refreshTimer = null }
}
