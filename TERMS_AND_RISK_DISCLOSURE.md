# Lorica Protocol — Terms of Use & Risk Disclosure (DRAFT)

> **⚠️ DRAFT — NOT YET LEGALLY REVIEWED.**
> This document was prepared as a plain-language starting point by an AI assistant, **not a lawyer**. It is **not legal advice** and is **not fit for use as-is**. It must be reviewed, corrected, and completed by qualified legal counsel licensed in the relevant jurisdiction(s) before it is published, shown to any participant, or relied upon. Items in `[BRACKETS]` require decisions only your counsel should make.

---

**Last updated:** `[DATE]`
**Operator / publisher:** `[LEGAL ENTITY OR INDIVIDUAL NAME, if any]`
**Contact:** `[CONTACT EMAIL]`

By accessing the Lorica Protocol interface or interacting with the Lorica Protocol smart contracts (together, the "**Protocol**"), you ("**you**," a "**Member**") acknowledge that you have read, understood, and agree to these Terms of Use and Risk Disclosure (the "**Terms**"). **If you do not agree, do not use the Protocol.**

---

## 1. What Lorica is (and is not)

Lorica is an experimental, non-custodial, smart-contract-based tool that lets a small, vetted group ("**Founders Ring**") pool exposure to a specific, defined event: a depeg of USDC on the Base network. Members deposit USDC, which is supplied to the Aave V3 lending protocol to generate yield. A portion of that yield accumulates into protection reserves. If the Chainlink USDC/USD price feed reports a price below the defined threshold (currently **$0.95**) and the event is confirmed on-chain, eligible Members may claim a payout from those reserves.

**Lorica is NOT:**
- **Not insurance.** It is not an insurance policy, insurance product, or a regulated insurance arrangement, and the operator is not a licensed insurer. Nothing here creates an insurer/insured relationship.
- **Not a bank deposit, security, investment fund, or deposit account.** It is not FDIC-insured, not SIPC-protected, and not backed by any government or guaranty scheme.
- **Not investment, financial, legal, tax, or accounting advice.**
- **Not a custodian.** You control your own wallet and keys at all times; the operator never takes custody of your funds beyond the smart contracts' defined logic.

## 2. Eligibility & access

- Access is **invite-only** and limited to Members explicitly authorized ("Founders") in the Protocol's registry, up to a maximum of **10** Members.
- You represent that you are of legal age and have full capacity to enter these Terms in your jurisdiction.
- You represent that your use of the Protocol is **lawful in your jurisdiction**, and that you are not a resident of, or accessing from, any jurisdiction where such use is prohibited or would subject the Protocol or operator to registration or licensing requirements. `[COUNSEL: specify any excluded jurisdictions / sanctions screening / US-person treatment.]`
- You are solely responsible for your own regulatory, tax, and reporting obligations.

## 3. How it works (summary)

- **Deposit asset:** USDC (Circle) on Base.
- **Yield source:** Aave V3.
- **Yield split at each checkpoint:** 40% to your own protection reserve, 40% to a shared ring backstop, 20% to the protocol treasury.
- **Per-Member cap:** $15,000. **Ring tiers:** Ring 1 up to $1,000; Ring 2 up to $5,000; Ring 3 up to $15,000. **Total pool cap:** $50,000.
- **Withdrawal lock:** deposits are locked for **30 days**.
- **Claim eligibility:** you must have held a position for **90 days** before you are eligible to claim.
- **Depeg trigger:** Chainlink USDC/USD reported price below **$0.95**, subject to on-chain reporting and a confirmation delay.
- **Governance/admin:** a **2-of-3 multisig** controls administrative functions (e.g., pausing, parameter changes, adding/removing Members). No single party can act alone.

These parameters are set in the smart contracts and may be changed by the multisig; the contracts are the authoritative source of the current values.

## 4. What is protected — and what is NOT

**Potentially covered:** a USDC depeg on Base where the Chainlink USDC/USD price falls below the threshold, subject to eligibility, available reserves, confirmation, and the Protocol's rules.

**NOT covered (non-exhaustive):**
- Smart-contract bugs, exploits, or failures — in Lorica, Aave, Chainlink, USDC, or any dependency.
- Any price movement that does **not** cross the defined threshold, or that the oracle does not report.
- Other stablecoins, other assets, or other chains.
- Aave insolvency, illiquidity, or protocol risk; oracle failure, delay, or manipulation.
- Loss, theft, or compromise of your wallet, keys, or devices.
- Losses caused by your own error (e.g., wrong address, wrong network).
- Your actual dollar loss. **Payouts are parametric** — determined by a fixed formula tied to the trigger and available reserves — and may be **more or less than** any loss you actually experience, including zero if reserves are insufficient.

## 5. Payouts, reserves, and no guarantee

Payouts are limited to, and funded solely from, the on-chain protection reserves and ring backstop actually available at the time of a confirmed event. **There is no guarantee that any payout will be available, sufficient, or made at all.** The operator does not backstop, guarantee, or top up the reserves. Payout amounts are determined solely by the smart-contract logic.

## 6. Risks (read carefully)

- **Experimental & unaudited.** The Protocol has undergone an internal review only and has **not** received an independent professional security audit. Undiscovered vulnerabilities may exist.
- **Total loss risk.** You may lose some or all of your deposited funds. **Only deposit what you can afford to lose entirely.**
- **Smart-contract risk.** Code may contain bugs; blockchain transactions are irreversible.
- **Dependency risk.** The Protocol depends on Aave, USDC, Chainlink, the Base network, and wallet software; failure, downtime, depeg, or compromise of any of these may cause loss or prevent claims.
- **Oracle risk.** The depeg determination relies entirely on the Chainlink USDC/USD feed, which may be delayed, stale, incorrect, or manipulated.
- **Liquidity/withdrawal risk.** Funds are time-locked; you may be unable to withdraw when you wish.
- **Governance/admin risk.** The multisig can pause the Protocol and change parameters, which may affect your position.
- **Regulatory risk.** The legal and regulatory treatment of DeFi tools like this is unsettled and may change; future regulation could restrict or prohibit the Protocol.
- **Tax risk.** The tax treatment of deposits, yield, and payouts is uncertain and is your responsibility.

## 7. Non-custodial; your responsibilities

You are solely responsible for the security of your wallet, keys, and devices, for verifying contract addresses before signing, for the accuracy of your transactions, and for maintaining any records you require. The operator cannot reverse transactions, recover lost keys, or restore access.

## 8. No warranty

The Protocol is provided "**AS IS**" and "**AS AVAILABLE**," without warranties of any kind, express or implied, including merchantability, fitness for a particular purpose, non-infringement, availability, or that the Protocol will be uninterrupted, secure, or error-free. `[COUNSEL: confirm warranty disclaimer scope and any consumer-law carve-outs.]`

## 9. Limitation of liability

To the maximum extent permitted by law, the operator, its contributors, and affiliates shall not be liable for any indirect, incidental, special, consequential, exemplary, or punitive damages, or any loss of funds, profits, data, or goodwill, arising from or related to your use of the Protocol. `[COUNSEL: insert enforceable liability cap / carve-outs / jurisdiction-specific limits.]`

## 10. Assumption of risk & release

You knowingly and voluntarily assume all risks of using the Protocol, including total loss, and you release the operator and its contributors from claims arising out of such risks, to the extent permitted by law. `[COUNSEL: review enforceability; consider an indemnity clause.]`

## 11. Privacy & data

Blockchain transactions are public and permanent. Your wallet address, deposits, and claims are visible on-chain and cannot be deleted. The interface may be hosted via centralized (Cloudflare) and decentralized (IPFS/ENS) means. `[COUNSEL: add a privacy policy if any off-chain data (e.g., analytics, contact info) is collected.]`

## 12. Changes; termination

The operator may modify these Terms or the Protocol's parameters, pause the Protocol, or discontinue the interface. Continued use after changes constitutes acceptance. `[COUNSEL: define notice mechanism and how amended Terms are communicated to a closed group.]`

## 13. Governing law & dispute resolution

`[COUNSEL: specify governing law, venue, and dispute-resolution mechanism (e.g., arbitration, class-action waiver) appropriate to the operator's structure and Members' locations.]`

## 14. Acknowledgment

By using the Protocol, you acknowledge that you have read and understood these Terms and the risks, that you are not relying on any representation not contained here, and that you accept full responsibility for your participation.

---

### Notes for your lawyer (not part of the Terms)

1. **Threshold question — is this "insurance"?** The single most important legal question is whether a yield-funded, pooled, parametric payout on a defined event is characterized as insurance, a security, a swap/derivative, or none of the above, in each relevant jurisdiction. This drives licensing exposure. Please advise before onboarding anyone beyond the operator.
2. **US considerations:** securities law (Howey), CFTC/derivatives treatment, state insurance/money-transmission law, and sanctions/OFAC screening for Members.
3. **Operator structure:** whether to form an entity (and where), and how that affects liability, tax, and the disclaimers above.
4. **Founders Ring framing:** whether limiting to ≤10 vetted, sophisticated participants (and how they are vetted/represented) helps or hurts the analysis.
5. **Parametric payout language:** ensure Sections 4–5 accurately and defensibly describe that payouts are formula-based and reserve-limited, not indemnity.
6. **Consumer-protection overlays** that may override the warranty/liability limitations depending on Member locations.
