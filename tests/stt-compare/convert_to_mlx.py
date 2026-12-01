"""Converts a Hugging Face Whisper checkpoint (plain weights only) to the MLX layout used by the adapter.

  convert_to_mlx.py <hf folder> <reference mlx whisper folder> <output folder>

Only renames and transposes tensors. No code from the model folder is imported or run. The result's
tensor names and shapes must equal those of the reference model of the same architecture.
"""
import json
import os
import shutil
import sys

import mlx.core as mx

RENAME = [
    (".layers.", ".blocks."), (".self_attn_layer_norm.", ".attn_ln."), (".encoder_attn_layer_norm.", ".cross_attn_ln."),
    (".final_layer_norm.", ".mlp_ln."), (".self_attn.", ".attn."), (".encoder_attn.", ".cross_attn."),
    (".q_proj.", ".query."), (".k_proj.", ".key."), (".v_proj.", ".value."), (".out_proj.", ".out."),
    (".fc1.", ".mlp1."), (".fc2.", ".mlp2."),
]


def convert_name(name):
    name = name[len("model."):] if name.startswith("model.") else name
    if name == "encoder.embed_positions.weight":
        return "encoder.positional_embedding"
    if name == "decoder.embed_positions.weight":
        return "decoder.positional_embedding"
    if name == "decoder.embed_tokens.weight":
        return "decoder.token_embedding.weight"
    name = name.replace("encoder.layer_norm.", "encoder.ln_post.").replace("decoder.layer_norm.", "decoder.ln.")
    for old, new in RENAME:
        name = name.replace(old, new)
    return name


def main():
    source, reference, output = sys.argv[1:4]
    weights = mx.load(os.path.join(source, "model.safetensors"))
    wanted = mx.load(os.path.join(reference, "weights.safetensors"))
    with open(os.path.join(source, "config.json")) as handle:
        hf = json.load(handle)
    with open(os.path.join(reference, "config.json")) as handle:
        dims = json.load(handle)
    same = {"num_mel_bins": "n_mels", "d_model": "n_audio_state", "encoder_layers": "n_audio_layer",
            "decoder_layers": "n_text_layer", "vocab_size": "n_vocab", "encoder_attention_heads": "n_audio_head",
            "decoder_attention_heads": "n_text_head", "max_target_positions": "n_text_ctx"}
    for theirs, ours in same.items():
        if hf[theirs] != dims[ours]:
            raise SystemExit("architecture differs: %s=%s, expected %s" % (theirs, hf[theirs], dims[ours]))
    converted = {}
    for name, value in weights.items():
        new = convert_name(name)
        if new.endswith("conv1.weight") or new.endswith("conv2.weight"):
            value = value.swapaxes(1, 2)  # (out, in, width) -> (out, width, in)
        converted[new] = value.astype(mx.float16)
    ignored = set(converted) - set(wanted)
    # the encoder's position table is fixed (computed) in the MLX model
    if ignored - {"encoder.positional_embedding"}:
        raise SystemExit("unexpected tensors: %s" % sorted(ignored)[:5])
    converted = {name: value for name, value in converted.items() if name in wanted}
    missing = set(wanted) - set(converted) - {"encoder.positional_embedding", "alignment_heads"}
    if missing:
        raise SystemExit("missing tensors: %s" % sorted(missing)[:5])
    for name, value in converted.items():
        if tuple(value.shape) != tuple(wanted[name].shape):
            raise SystemExit("shape differs for %s: %s vs %s" % (name, value.shape, wanted[name].shape))
    # fixed tables of the base architecture that the checkpoint does not carry
    for name in ("encoder.positional_embedding", "alignment_heads"):
        if name in wanted and (name == "encoder.positional_embedding" or name not in converted):
            converted[name] = wanted[name]
    os.makedirs(output, mode=0o700, exist_ok=True)
    mx.save_safetensors(os.path.join(output, "weights.safetensors"), converted)
    shutil.copyfile(os.path.join(reference, "config.json"), os.path.join(output, "config.json"))
    print("converted %d tensors; reference has %d; names and shapes match" % (len(converted), len(wanted)))


if __name__ == "__main__":
    main()
