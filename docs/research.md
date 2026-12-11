# From multimodal experiments to a desktop companion

The original experiments use the official MELD train, development and test splits. They compare text, audio and video baselines, attention, combinations of inputs, and a quality-aware gate across three seeds.

![MELD test macro F1 by model, shown with training-seed standard deviation](../assets/model_comparison.png)

The best mean test macro F1 was 43.77% for text plus audio. The full quality-aware gate scored 43.30%, and text alone scored 43.01%. Removing text strongly hurt the gate. These measurements come from MELD's scripted English conversations, not from a live desktop camera, a Mandarin data set or an assessment of how well the companion supports users.

The Mac product builds on the separation between available signals and response selection. It adds a dedicated camera-expression model, bilingual voice interaction, reply options for uncertain inputs and explicit control over camera participation.
