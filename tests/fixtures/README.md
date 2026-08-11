# SYNTHETIC FIXTURES. NOT MEASUREMENT DATA.

Nothing in this directory came from a model. Every record here was written by hand
to exercise a code path, and every one carries `"synthetic": true`.

`replicate_synthetic.jsonl` is a stand-in for a replicate run: the same schema
`thinktrace.runner --tag rep2` produces, with grade flips at rates chosen rather
than observed. It exists for one reason. The sabotage that attacks the
self-disagreement floor needs the floor code path to be live, and that path returns
early when no replicate file exists. Without a file the attack patches a line that
never executes, changes nothing downstream, and proves nothing about the detector.
With this file the path runs, the patch changes the output, and the detector either
catches it or does not.

**This is not a substitute for the measurement.** The published floor in
`results/summary.json` reads `"measured": false`, every cell carries
`"clears_noise_floor": null`, and `scripts/verify.sh` fails if a floor is ever
claimed as measured with no replicate data behind it, or if any published floor
turns out to have been computed from records marked synthetic. Proving the detector
works and measuring the real number are two different jobs, and only the second one
needed a GPU that was not available.

The guard against this directory being mistaken for data is itself sabotaged and
proven: `synthetic-fixture-published-as-data` repoints the real analysis at this
file and requires a check to scream.
