"""Build personal signed Shortcuts for the VoiceOS iCloud inbox on macOS."""
from pathlib import Path
import plistlib
import subprocess
import tempfile
import uuid


def action(name, **params):
    return dict(WFWorkflowActionIdentifier="is.workflow.actions." + name,
                WFWorkflowActionParameters=dict(UUID=str(uuid.uuid4()).upper(), **params))


def output(step):
    return dict(Type="ActionOutput", OutputUUID=step["WFWorkflowActionParameters"]["UUID"])


def token(item):
    return dict(WFSerializationType="WFTextTokenAttachment", Value=item)


def path(identifier, ext):
    prefix = "/VoiceOS-"
    return dict(WFSerializationType="WFTextTokenString",
                Value=dict(string=prefix + "\ufffc." + ext,
                           attachmentsByRange={"{%d, 1}" % len(prefix): output(identifier)}))


def build(image):
    name = "VoiceOS 截图记账" if image else "VoiceOS 记一笔"
    capture = (action("image.convert", WFInput=token(dict(Type="ExtensionInput")), WFImageFormat="PNG")
               if image else action("ask", WFInputType="Text", WFAskActionPrompt="记一笔，例如「微信可乐 3.5 元」"))
    stamp = action("number.random", WFRandomNumberMinimum="100000000", WFRandomNumberMaximum="999999999", WFMin="100000000", WFMax="999999999")
    save = action("documentpicker.save", WFInput=token(output(capture)), WFAskWhereToSave=False,
                  WFFileDestinationPath=path(stamp, "png" if image else "txt"),
                  WFSaveFileOverwrite=False, WFFileStorageService="iCloud Drive")
    workflow = dict(WFWorkflowName=name, WFWorkflowClientVersion="2605",
                    WFWorkflowIcon=dict(WFWorkflowIconStartColor=946986751, WFWorkflowIconGlyphNumber=59651),
                    WFWorkflowTypes=["ActionExtension"] if image else [],
                    WFWorkflowInputContentItemClasses=["WFImageContentItem"] if image else [],
                    WFWorkflowActions=[capture, stamp, save])
    with tempfile.TemporaryDirectory() as folder:
        unsigned = Path(folder, name + ".shortcut")
        unsigned.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
        destination = Path.cwd() / unsigned.name
        subprocess.run(["shortcuts", "sign", "-i", unsigned, "-o", destination,
                        "--mode", "people-who-know-me"], check=True)


if __name__ == "__main__":
    build(False)
    build(True)
