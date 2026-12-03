# Izandla One Money — activation checklist

The Money pages and server endpoints are committed, but live sponsor funding and bank transfers are NOT active until the database migrations and provider settings below are completed.

## 1. Apply the database migrations

In Supabase Dashboard → SQL Editor, run these two files in this order:

1. supabase/migrations/20261203_izandla_money.sql
2. supabase/migrations/20261203_izandla_money_payouts.sql

Run each entire file once. The first creates sponsor, campaign, activity, ledger and payout tables. The second adds secure Paystack recipient references and automatic payout queuing.

## 2. Set Vercel environment variables

In Vercel → Izandla One project → Settings → Environment Variables, add these for Production (and Preview only if you intentionally test there):

- SUPABASE_URL — the Supabase project URL.
- SUPABASE_ANON_KEY — the Supabase publishable key (or use SUPABASE_PUBLISHABLE_KEY).
- SUPABASE_SERVICE_ROLE_KEY — Supabase service-role key. Server-side only; never put it in HTML, GitHub source, or a browser variable.
- PAYSTACK_SECRET_KEY — Paystack secret key. Server-side only.
- CRON_SECRET — a long random secret used to protect the scheduled payout processor.

Redeploy the Production project after adding the variables. Never send these secret values in chat or commit them to GitHub.

## 3. Configure Paystack

Use a verified Paystack business account and complete Paystack's eligibility checks for South African transfers. Start with test keys and test recipients. Confirm the transfer feature is enabled and that the Paystack balance can cover the transfer and applicable fees.

Set the Paystack webhook URL to:

https://izandla-one.vercel.app/api/money/paystack-webhook

Subscribe to transfer events: transfer.success, transfer.failed, and transfer.reversed. The webhook verifies Paystack's signature before changing payout status.

Paystack's South African bank recipient type is basa, currency is ZAR. South African account resolution is not available through the standard recipient flow, so members must carefully double-check the account number and bank before saving it. Fully automated transfers require the merchant's transfer approval settings to permit automated release; if Paystack requests OTP, the payout remains processing until the merchant completes the required approval.

## 4. How the money flow works

1. A business applies as a sponsor.
2. Izandla reviews and approves the sponsor.
3. The sponsor submits a campaign proposal and payment reference.
4. Izandla checks the actual bank receipt. A campaign only activates when confirmed deposits cover its full budget.
5. A member completes a campaign and submits proof.
6. An administrator reviews the proof. Approval credits the server-controlled wallet ledger.
7. When approved earnings reach R100 and the member has a saved Paystack bank recipient, the database automatically queues the payout.
8. The Money page can dispatch a queued payout while open; the scheduled Vercel job also checks the queue daily. Paystack webhooks reconcile the final result.

The R100 minimum applies to payout requests. Pending, rejected and cancelled activities do not create spendable earnings. A queued or processing payout is not a completed bank transfer. The scheduled job checks once per day; opening the Money page can attempt a queued transfer sooner.

## 5. Important controls

- Never pay rewards from an unfunded campaign.
- Never approve a sponsor deposit until it appears in the business bank account.
- Never mark a payout paid without a successful Paystack confirmation or verified bank proof.
- Bank account numbers are sent to Paystack when a member saves a recipient; Izandla stores the recipient code and last four digits, not the full account number.
- The admin Money page is /money-admin.html; the member Money page is /money.html.
- The payout cron is daily at 07:00 UTC (09:00 South Africa time, with Vercel's schedule timing window). A member opening Money can also trigger their queued payout immediately.
