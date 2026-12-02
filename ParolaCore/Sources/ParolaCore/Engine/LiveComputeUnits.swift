/// Where live text and dictation run their speech model. The Neural Engine is the default and uses the least power;
/// the GPU can be quicker on some Macs; the CPU alone leaves both free for other work.
public enum LiveComputeUnits: String, Sendable, CaseIterable {
    case neuralEngine, graphics, processor
}
