# Try nightly build history

Try uses App Maker's SQLite recorder from the exact reviewed commit in
`app-maker-history.rev`. Mirror synchronization prepares the commit before
the offline build. A missing mirror or unavailable SQLite ledger does not
prevent Try from building. This pin is only for the recorder; it does not
change composition, release tags or signing.

The updater shares one run ID across warm, build, Cargo checks, package,
verification, signing and delivery. A no-change update is recorded as skipped;
delivery of an already built candidate is recorded as reused. A failed delivery
is recorded as failed even though the updater still exits zero to avoid a
duplicate alert. The signed release and live database backup are unchanged.

The persistent ledger defaults to `.local/build-history.sqlite3` in the
operator checkout, with Cargo reports under `.local/build-reports/`.
Use `BILIBI_TRIAL_HISTORY_DIR` for a different **private history-only**
directory. The check container needs that directory to be writable for SQLite
journals and timing reports. Set `BILIBI_BUILD_HISTORY=off` to bypass recording.
Neither the ledger nor reports are release artifacts.
