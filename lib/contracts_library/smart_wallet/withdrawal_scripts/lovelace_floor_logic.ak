//// Smart wallet: the `lovelace_floor` withdrawal script's logic. Keeps a
//// minimum lovelace balance locked in the wallet, where the minimum is read
//// from a Settings instance rather than fixed at compile time.
////
//// A stateless withdraw-0 spender: it refuses any spend that leaves the
//// wallet holding less than the floor. Whoever controls the Settings instance
//// lowers (or raises) the floor with a Settings propose/apply, so every change
//// is announced on chain and takes effect only after the Settings delay. This
//// gives staged releases on top of the wallet: lock the whole balance, then
//// lower the floor one step at a time as milestones are met.

use cardano/address.{Credential}
use cardano/assets.{AssetName, Lovelace, PolicyId}
use cardano/transaction.{Transaction}
use contracts_library/settings/utils.{get_settings_datum}
use contracts_library/smart_wallet/checks.{sum_at_credential}

/// The Settings value this script reads: the wallet may never be left with
/// less than `floor` lovelace. A single-field constructor (`Constr(0, [Int])`),
/// so it is admissible to the typed Settings validator.
pub type LovelaceFloor {
  floor: Lovelace,
}

/// Floor check: what the wallet keeps is at least the floor.
pub fn kept_at_or_above_floor(kept: Lovelace, floor: Lovelace) -> Bool {
  kept >= floor
}

/// Lovelace the wallet keeps after `self`: the sum over outputs at `wallet`
/// carrying the `wallet_token_name` NFT. NFT-less outputs at the wallet
/// address are not wallet funds and do not count.
///
/// > [!WARNING]
/// > `wallet` must be a `Script` credential: the sum `expect`s `Script(_)` and
/// > fails otherwise.
pub fn lovelace_kept(
  self: Transaction,
  wallet: Credential,
  wallet_token_name: AssetName,
) -> Lovelace {
  assets.lovelace_of(sum_at_credential(self.outputs, wallet, wallet_token_name))
}

/// The floor in force: the `current` value of the Settings instance whose NFT
/// is `settings_token_name` under `settings_policy`, read from the reference
/// inputs. A proposed `next` value has no effect until it is applied.
///
/// > [!CAUTION]
/// > The Settings UTxO is located only by its NFT. Pass `settings_policy` /
/// > `settings_token_name` as validator **parameters**, never from a datum or
/// > redeemer: under any other policy, whoever can mint the token chooses the
/// > floor. See
/// > [`get_settings_datum`](../../settings/utils.html#get_settings_datum).
///
/// > [!WARNING]
/// > The Settings UTxO must be a reference input and its `current` value must
/// > decode as `LovelaceFloor`; otherwise the transaction **fails**.
pub fn floor_of(
  self: Transaction,
  settings_policy: PolicyId,
  settings_token_name: AssetName,
) -> Lovelace {
  let datum = get_settings_datum(self, settings_policy, settings_token_name)
  expect value: LovelaceFloor = datum.current
  value.floor
}

/// Whole-transaction floor check: the lovelace on NFT-bearing outputs at
/// `wallet` is at least the floor held in the Settings instance.
///
/// > [!CAUTION]
/// > The floor binds `Spend` only. Whoever holds the wallet's `admin` can still
/// > remove this script with `UpdatePermissions` or `Close` the wallet, so it
/// > protects funds from the wallet's members, not from its admin. A floor of
/// > zero or below enforces nothing.
///
/// > [!WARNING]
/// > `wallet` must be a `Script` credential, and the Settings instance must be
/// > a reference input (see `floor_of`); otherwise the transaction **fails**.
/// > If `wallet` / `wallet_token_name` do not identify the wallet being spent,
/// > nothing counts as kept and **every spend fails** while the floor is
/// > positive.
pub fn within_lovelace_floor(
  self: Transaction,
  wallet: Credential,
  wallet_token_name: AssetName,
  settings_policy: PolicyId,
  settings_token_name: AssetName,
) -> Bool {
  kept_at_or_above_floor(
    lovelace_kept(self, wallet, wallet_token_name),
    floor_of(self, settings_policy, settings_token_name),
  )
}
