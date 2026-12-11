# Research appendix: MELD benchmark

This benchmark predates the current Mac companion. It supported an earlier web prototype; the plot below shows offline model comparison, not a screenshot of either product or a test of the Mac app's webcam.

The experiments use the official [MELD](https://affective-meld.github.io/) train, development and test splits. Eleven configurations compare text, audio and video baselines, attention, combinations of inputs, and a quality-aware gate across three seeds. The repository does not redistribute the recordings or transcripts.

![MELD test macro F1 by model, shown with training-seed standard deviation](../assets/model_comparison.png)

The best mean test macro F1 was 43.77% for text plus audio. The full quality-aware gate scored 43.30%, and text alone scored 43.01%. Removing text strongly hurt the gate. These measurements come from MELD's scripted English conversations, not from a live desktop camera, a Mandarin data set or an assessment of how well the companion supports users.

The engineering lesson carried into [the Mac app](architecture.md) is to handle missing signals explicitly and keep sensing separate from response selection. The Mac app's optional camera-expression model is a different component.
