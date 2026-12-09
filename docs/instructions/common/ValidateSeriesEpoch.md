# ValidateSeriesEpoch

[Source](../../../contracts/instructions/common/ValidateSeriesEpoch.sol)

`ValidateSeriesEpoch` checks that the epoch encoded in an order matches the maker's current epoch for that series. The maker can cancel all orders at the current epoch by advancing the series once.

### Encoding

`[uint32 seriesId, uint32 epoch]`

`seriesId`: the maker's identifier for a group of orders. Each maker has a separate counter for each series on each router.

`epoch`: the counter value required to fill the order. A new series starts at zero.

### Use case

A maker can rotate several orders at once by advancing their series. The maker can also sign orders for future epochs and activate each batch when needed.

### Example

The maker signs three batches of orders for series `7`, one for each of epochs `0`, `1`, and `2`. Only batch `0` is active at first. Calling `seriesEpochIncrease(7)` cancels batch `0` and activates batch `1`. Calling it again cancels batch `1` and activates batch `2`.

### Composition and order

Place `ValidateSeriesEpoch` before pricing and before any branch that should be cancelled with the series.

### Limitations

The opcode does not advance the epoch or track how much has been filled. Epoch advancement is a maker privilege.
