use aiken/fuzz
use cardano/address.{Credential, Script, from_script, from_verification_key}
use cardano/assets.{Assets}
use cardano/certificate.{Certificate, RegisterCredential, UnregisterCredential}
use cardano/transaction.{
  InlineDatum, Input, NoDatum, Output, OutputReference, Transaction, placeholder,
}
use contracts_library/settings/types.{SettingsDatum} as settings_types
use contracts_library/smart_wallet/types.{WalletDatum}
use contracts_library/smart_wallet/withdrawal
use contracts_library/smart_wallet/withdrawal_scripts/lovelace_floor_logic.{
  LovelaceFloor, floor_of, kept_at_or_above_floor, lovelace_kept,
  within_lovelace_floor,
}

const own_hash = #"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

const wallet_policy =
  #"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

const settings_policy =
  #"cccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

const forged_policy =
  #"dddddddddddddddddddddddddddddddddddddddddddddddddddddddd"

const payee_key = #"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"

const tx_id =
  #"0000000000000000000000000000000000000000000000000000000000000000"

const wallet_token = "wallet"

const settings_token = "settings"

const ada = 1_000_000

fn wallet() -> Credential {
  Script(wallet_policy)
}

fn nft() -> Assets {
  assets.from_asset(wallet_policy, wallet_token, 1)
}

fn wallet_datum() -> WalletDatum {
  let canonical: Data = 0
  WalletDatum { spenders: [Pair(own_hash, canonical)], depositors: [] }
}

fn wallet_output(lovelace: Int) -> Output {
  Output {
    address: from_script(wallet_policy),
    value: assets.merge(assets.from_lovelace(lovelace), nft()),
    datum: InlineDatum(wallet_datum()),
    reference_script: None,
  }
}

fn wallet_input(lovelace: Int) -> Input {
  Input {
    output_reference: OutputReference { transaction_id: tx_id, output_index: 0 },
    output: wallet_output(lovelace),
  }
}

fn payee_output(lovelace: Int) -> Output {
  Output {
    address: from_verification_key(payee_key),
    value: assets.from_lovelace(lovelace),
    datum: NoDatum,
    reference_script: None,
  }
}

/// A Settings UTxO under `policy` with the given datum.
fn settings_input_with(policy: ByteArray, datum: SettingsDatum) -> Input {
  Input {
    output_reference: OutputReference { transaction_id: tx_id, output_index: 9 },
    output: Output {
      address: from_script(policy),
      value: assets.merge(
        assets.from_lovelace(2 * ada),
        assets.from_asset(policy, settings_token, 1),
      ),
      datum: InlineDatum(datum),
      reference_script: None,
    },
  }
}

/// A Settings UTxO under `policy` whose `current` floor is `floor`.
fn settings_input(policy: ByteArray, floor: Int) -> Input {
  let current: Data = LovelaceFloor { floor }
  settings_input_with(
    policy,
    SettingsDatum { current, next: None, next_apply: None },
  )
}

/// Pay `paid` out of a wallet holding `held` while the floor is `floor`.
fn spend_tx(held: Int, paid: Int, floor: Int) -> Transaction {
  Transaction {
    ..placeholder,
    inputs: [wallet_input(held)],
    reference_inputs: [settings_input(settings_policy, floor)],
    outputs: [payee_output(paid), wallet_output(held - paid)],
  }
}

/// The `withdraw` handler as a reference validator wires it: the stateless
/// guard plus `within_lovelace_floor`.
fn withdraw(self: Transaction) -> Bool {
  withdrawal.reference_withdraw(
    self,
    wallet(),
    wallet_token,
    own_hash,
    withdrawal.Spender,
    fn(t) {
      within_lovelace_floor(
        t,
        wallet(),
        wallet_token,
        settings_policy,
        settings_token,
      )
    },
  )
}

/// The `publish` handler as a reference validator wires it.
fn publish(self: Transaction, certificate: Certificate) -> Bool {
  withdrawal.reference_publish(
    certificate,
    self,
    wallet(),
    wallet_token,
    withdrawal.Spender,
    withdrawal.stateless_data_valid,
  )
}

// ----------------------------------------------------------- the floor

test floor_pays_from_released_balance() {
  // 500 held, 300 locked: 200 is spendable and 150 leaves.
  withdraw(spend_tx(500 * ada, 150 * ada, 300 * ada))
}

test floor_pays_exactly_down_to_floor() {
  withdraw(spend_tx(500 * ada, 200 * ada, 300 * ada))
}

test floor_one_lovelace_below_rejected() fail {
  withdraw(spend_tx(500 * ada, 200 * ada + 1, 300 * ada))
}

test floor_whole_balance_locked_rejected() fail {
  withdraw(spend_tx(500 * ada, 1 * ada, 500 * ada))
}

test floor_zero_releases_everything() {
  withdraw(spend_tx(500 * ada, 499 * ada, 0))
}

test floor_no_wallet_output_rejected() fail {
  // Everything leaves and no NFT-bearing output stays behind.
  let tx = spend_tx(500 * ada, 200 * ada, 300 * ada)
  withdraw(Transaction { ..tx, outputs: [payee_output(500 * ada)] })
}

test floor_counts_authenticated_continuation_only() fail {
  // 400 leave the wallet; an NFT-less output at the wallet address would
  // "keep" 300 if it counted.
  let tx = spend_tx(500 * ada, 400 * ada, 300 * ada)
  let stray = Output {
    address: from_script(wallet_policy),
    value: assets.from_lovelace(300 * ada),
    datum: InlineDatum(wallet_datum()),
    reference_script: None,
  }
  within_lovelace_floor(
    Transaction { ..tx, outputs: [stray, ..tx.outputs] },
    wallet(),
    wallet_token,
    settings_policy,
    settings_token,
  )
}

test lovelace_kept_ignores_stray_output() {
  let stray = Output {
    address: from_script(wallet_policy),
    value: assets.from_lovelace(300 * ada),
    datum: NoDatum,
    reference_script: None,
  }
  let tx = Transaction {
    ..placeholder,
    outputs: [stray, wallet_output(100 * ada), payee_output(50 * ada)],
  }
  lovelace_kept(tx, wallet(), wallet_token) == 100 * ada
}

// ------------------------------------------------- reading the floor

test floor_of_reads_current() {
  floor_of(spend_tx(500 * ada, 0, 300 * ada), settings_policy, settings_token) == 300 * ada
}

test floor_pending_release_not_applied_rejected() fail {
  // A lower floor is proposed but not yet applied: `current` still binds.
  let current: Data = LovelaceFloor { floor: 300 * ada }
  let next: Data = LovelaceFloor { floor: 0 }
  let tx = spend_tx(500 * ada, 400 * ada, 300 * ada)
  withdraw(
    Transaction {
      ..tx,
      reference_inputs: [
        settings_input_with(
          settings_policy,
          SettingsDatum { current, next: Some(next), next_apply: Some(1_000) },
        ),
      ],
    },
  )
}

test floor_forged_settings_rejected() fail {
  // Settings under another policy claiming nothing is locked.
  let tx = spend_tx(500 * ada, 400 * ada, 300 * ada)
  withdraw(
    Transaction { ..tx, reference_inputs: [settings_input(forged_policy, 0)] },
  )
}

test floor_missing_settings_rejected() fail {
  let tx = spend_tx(500 * ada, 100 * ada, 300 * ada)
  withdraw(Transaction { ..tx, reference_inputs: [] })
}

test floor_settings_wrong_shape_rejected() fail {
  let current: Data = 300 * ada
  let tx = spend_tx(500 * ada, 100 * ada, 300 * ada)
  withdraw(
    Transaction {
      ..tx,
      reference_inputs: [
        settings_input_with(
          settings_policy,
          SettingsDatum { current, next: None, next_apply: None },
        ),
      ],
    },
  )
}

// ------------------------------------------------------- registration

test floor_unregistered_out_of_band_rejected() fail {
  // The wallet still lists the script, so dropping its registration (which
  // would block every spend) is refused.
  publish(
    spend_tx(500 * ada, 100 * ada, 300 * ada),
    UnregisterCredential { credential: Script(own_hash), refund: Never },
  )
}

test floor_registers_with_canonical_marker() {
  publish(
    Transaction { ..placeholder, outputs: [wallet_output(500 * ada)] },
    RegisterCredential { credential: Script(own_hash), deposit: Never },
  )
}

// --------------------------------------------------------- properties

/// `(held, paid, floor)`, with what the wallet keeps drawn at the floor, one
/// lovelace below it, or anywhere, so both outcomes and the boundary are hit.
fn floor_scenario() -> Fuzzer<(Int, Int, Int)> {
  let floor <- fuzz.and_then(fuzz.int_between(1, 1_000_000_000))
  let kept <- fuzz.and_then(
    fuzz.either3(
      fuzz.constant(floor),
      fuzz.constant(floor - 1),
      fuzz.int_between(0, 2_000_000_000),
    ),
  )
  let paid <- fuzz.map(fuzz.int_between(0, 1_000_000_000))
  (kept + paid, paid, floor)
}

test prop_kept_at_or_above_floor((held, paid, floor) via floor_scenario()) {
  let kept = held - paid
  let expected = kept >= floor
  fuzz.label_if(@"at-floor", kept == floor)
  fuzz.label_if(@"accepted", expected)
  fuzz.label_if(@"rejected", !expected)
  kept_at_or_above_floor(kept, floor) == expected
}

/// Through the stateless guard, as a reference validator runs it: a spend
/// passes exactly when the wallet keeps at least the floor.
test prop_floor_withdraw_exact((held, paid, floor) via floor_scenario()) {
  let expected = held - paid >= floor
  fuzz.label_if(@"accepted", expected)
  fuzz.label_if(@"rejected", !expected)
  withdraw(spend_tx(held, paid, floor)) == expected
}
