#!/usr/bin/env python3
"""Writes the small stand-ins for the one-step drawer to Tests/Fixtures/models. They have the inputs and outputs of
the real ones and draw something easy to check: a scene comes back as it is, a portrait as its negative.

    pip install coremltools numpy && python3 ci/models/make_stand_ins.py
"""
import shutil
import tempfile
from pathlib import Path

import coremltools as ct
import numpy as np
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types

OUT = Path(__file__).resolve().parents[2] / "Tests/Fixtures/models"


def model(side, kind):
    """`kind`: "switch" has the input `portrait`; "scene" and "portrait" draw only one of them."""
    specs = [mb.TensorSpec(shape=(1, 3, side, side), dtype=types.fp32)]
    inputs = [ct.ImageType(name="photo", shape=(1, 3, side, side), color_layout=ct.colorlayout.RGB)]
    if kind == "switch":
        specs.append(mb.TensorSpec(shape=(1,), dtype=types.fp32))
        inputs.append(ct.TensorType(name="portrait", shape=(1,), dtype=np.float32))

    # Weights too small to see, so that the package has a weight file like the real one.
    faint = np.linspace(0, 0.01, 3 * side, dtype=np.float32).reshape(1, 3, side, 1)

    def negative(photo):
        return mb.sub(x=np.float32(255), y=photo)

    if kind == "switch":
        @mb.program(input_specs=specs, opset_version=ct.target.iOS18)
        def program(photo, portrait):
            photo = mb.add(x=photo, y=faint)
            scene = mb.mul(x=photo, y=mb.sub(x=np.float32(1), y=portrait))
            return mb.add(x=scene, y=mb.mul(x=negative(photo), y=portrait), name="anime")
    else:
        @mb.program(input_specs=specs, opset_version=ct.target.iOS18)
        def program(photo):
            photo = mb.add(x=photo, y=faint)
            if kind == "portrait":
                return mb.sub(x=np.float32(255), y=photo, name="anime")
            return mb.mul(x=photo, y=np.float32(1), name="anime")

    made = ct.convert(program, inputs=inputs, minimum_deployment_target=ct.target.iOS18, skip_model_load=True)
    # The converter gives a hand-written program array outputs only: say that this one is a picture.
    spec = made.get_spec()
    picture = spec.description.output[0].type.imageType
    picture.width = picture.height = side
    picture.colorSpace = spec.description.input[0].type.imageType.colorSpace
    return ct.models.MLModel(spec, weights_dir=made.weights_dir, skip_model_load=True)


def save(name, made):
    target = OUT / f"{name}.mlpackage"
    shutil.rmtree(target, ignore_errors=True)
    made.save(str(target))


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    save("one-function", model(512, "switch"))
    save("small-tile", model(256, "switch"))
    save("faces", model(512, "portrait"))
    with tempfile.TemporaryDirectory() as folder:
        both = ct.utils.MultiFunctionDescriptor()
        for name, kind in [("anime", "scene"), ("portrait", "portrait")]:
            path = f"{folder}/{name}.mlpackage"
            model(512, kind).save(path)
            both.add_function(path, src_function_name="main", target_function_name=name)
        both.default_function_name = "anime"
        target = OUT / "two-functions.mlpackage"
        shutil.rmtree(target, ignore_errors=True)
        ct.utils.save_multifunction(both, str(target))
