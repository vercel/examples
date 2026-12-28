# Reopen a stock forecast from a Vercel Function

A customer closes a tab while a report runs. The next request may land on a
different function instance. How do you check the same job without running it
again?

[The function](api/forecast.ts) has one read path and no submit path. An
anonymous request runs a small TypeScript control locally. An operator can
also check a single saved Primitive run. The Function reads the receipt from
server configuration, so it needs no local file or warm instance.

Use the hosted path for a calculation that can run on a small snapshot. If the
answer depends on live PostgreSQL rows, keep the query with the database.
The control here is small enough to run in the request.

## Demo

[Deploy with Vercel](https://vercel.com/new/clone?repository-url=https%3A%2F%2Fgithub.com%2Fvercel%2Fexamples%2Ftree%2Fmain%2Fsolutions%2Fread-a-stock-forecast).

For a manual deployment, select this directory as the project root with the
Other framework preset and Node 24. Leave all three variables unset.
Choose **Lose a reply**, reload the page and choose **Read forecast**.
The browser discards the first response. It can read the same control
from a fresh instance because the function uses a fixed seed. The result
is 6.23%. Of 10,000 synthetic months with 350 units in stock, 623 ran
short by a total of 9,774 units.

Visit `/api/forecast` to see the JSON. The public demo never calls
Primitive. To check a real background job, keep the original run ID
and read its saved result. The test shows how that works without a key.

## Try losing a response locally

Use Node 24.24+ on 24.x. From this directory, install the dependencies and
run the test. Only the install needs a network connection.

```sh
npm install --ignore-scripts --no-audit --no-fund
npm test
```

The test runs the Function and SDK against simulated HTTP. It sees a pending
run, discards the first completed response and reads the same answer again.
No account, credit or deployment is needed.

## Optional operator check

This example is for one operator and one fixed synthetic report. Never put
a run key, deployment credential, customer data or the records folder in this
project. For multiple users, store receipts by owner in a database and
check the current session and permissions on every read.

**Already tried submitting?** [Read the original records][read]. Never
submit again to find a missing response. Continue only with a confirmed
`accepted` receipt for the original forecast.

**Starting from scratch?** The hosted calculation requires a verified account,
a development project and credit. Work in a separate private folder on
macOS or Linux.

1. [Run the stock forecast][forecast] with First Worker 0.57.0. Keep
   `demo-1`, `sample.json` and the `measure` stage unchanged. Check for
   `matchesSavedResult: true`.
2. Set `forecast=$(cd forecast-worker && pwd -P)`. [Check the bundle][bundle]
   with the verified CLI and `mode=terminal`. Use the same
   `npx --workspaces=false --ignore-scripts --yes @primitivesystemsdev/first-worker@0.57.0`
   in place of `"${first:?}"`. Both previews land in `forecast-worker/`.
   Skip the preview copy step.
3. Run `cd "$forecast" && scratch=$forecast && stage="$forecast/review"`.
   [Get the terminal helper][terminal] and follow
   the guide through **Review one run**. Set `local_id=demo-1`. Approve the
   upload and the cost of one run separately. Remove the run key after the
   attempt. Keep the original records and project IDs.

In the same private shell, return to this example. Keep `records`,
`JOBS_WORKSPACE_ID` and `JOBS_PROJECT_ID` set as in the terminal guide.
The inspection runs offline with the cached package. Stop on any error.
Inspect only the original private directory after the terminal helper exits.

```sh
set +x
unset JOBS_API_KEY
npx --offline --workspaces=false --ignore-scripts --yes @primitivesystemsdev/first-worker@0.57.0 --inspect-trial "${records:?}" |
  node receipt.mjs "${records:?}"
```

Keep the output private. Check the four IDs against the original project,
deployment and receipt. In a trusted deployment only, set the three
[server variables](.env.example) and redeploy. Keep them out of shared previews.

- `FORECAST_RECEIPT` holds that one line of JSON.
- `FORECAST_READ_KEY` is a separate development project key with only `read`.
- `FORECAST_OWNER_TOKEN` is a new random 32-byte value in lowercase hex from
  your secret manager. Only the operator should have it.

To check from a trusted terminal, inject only the owner token there and
replace the URL with your deployment’s HTTPS endpoint.

```sh
node --input-type=module <<'JS'
const token = process.env.FORECAST_OWNER_TOKEN
if (!/^[0-9a-f]{64}$/.test(token ?? '')) throw Error('Set the owner token')
const url = new URL('PASTE_YOUR_TRUSTED_HTTPS_ENDPOINT_HERE')
if (url.protocol !== 'https:' || url.pathname !== '/api/forecast') throw Error('Check URL')
const response = await fetch(url, {
  headers: { authorization: 'Bearer ' + token }, redirect: 'error'
})
console.log(response.status, await response.json())
JS
```

A `202` means check the same receipt later. A `200` with `verified run` means
the SDK checked the run evidence and the answer matched the control.
Any other response is inconclusive. Keep the original records. Revoke the
read key and remove the three variables after the comparison.

[forecast]: https://github.com/primitivesystemsdev/examples/blob/56ffaeda9bc0e33572aca7dd6cb044dc7f556d0d/examples/first-worker-package/README.md#forecast-stock-for-a-serverless-app
[bundle]: https://github.com/primitivesystemsdev/examples/blob/56ffaeda9bc0e33572aca7dd6cb044dc7f556d0d/examples/bring-a-job/README.md#check-the-npm-forecast
[terminal]: https://github.com/primitivesystemsdev/examples/blob/56ffaeda9bc0e33572aca7dd6cb044dc7f556d0d/examples/bring-a-job/TERMINAL.md#get-the-terminal-helper
[read]: https://github.com/primitivesystemsdev/examples/blob/56ffaeda9bc0e33572aca7dd6cb044dc7f556d0d/examples/bring-a-job/TERMINAL.md#read-the-original-records
