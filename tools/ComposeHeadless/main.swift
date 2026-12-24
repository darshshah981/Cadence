import Testing

@main
struct ComposeHeadless {
    static func main() async {
        let _: Never = await Testing.__swiftPMEntryPoint()
    }
}
