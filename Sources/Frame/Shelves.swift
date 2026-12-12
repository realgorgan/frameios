#if os(iOS)
import SwiftUI
#if SWIFT_PACKAGE
import FrameCore
#endif

struct ProfileToolbar: ToolbarContent {
    @EnvironmentObject private var household: Household
    @State private var showing = false
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { showing = true } label: {
                Text(String((household.active?.name ?? "F").prefix(1)).uppercased()).font(.headline.bold()).foregroundStyle(.black)
                    .frame(width:32,height:32).background(.mint,in:Circle()).frame(minWidth:44,minHeight:44)
            }.buttonStyle(.plain).accessibilityLabel("Profile and settings")
            .sheet(isPresented: $showing) { MyFrame().presentationDragIndicator(.visible) }
        }.sharedBackgroundVisibility(.hidden)
    }
}

struct MyListScreen: View {
    @EnvironmentObject var household: Household
    var body: some View {
        NavigationStack {
            ScrollView {
                let saved = household.active?.list ?? []
                if saved.isEmpty {
                    ContentUnavailableView("Your list is empty", systemImage: "bookmark", description: Text("Tap My List on a title to keep it here."))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 138))], spacing: 20) {
                        ForEach(saved, id: \.key) { title in
                            MediaCard(movie: title)
                                .contextMenu { Button("Remove from My List") { household.toggleList(title) } }
                        }
                    }.padding()
                }
            }.navigationTitle("My List").toolbar { ProfileToolbar() }
        }
    }
}

struct ResumeRow: View {
    let title: String
    let movies: [Movie]
    let editable: Bool
    @EnvironmentObject var model: AppState
    @EnvironmentObject var household: Household
    @ScaledMetric private var width: CGFloat = 200
    var body: some View {
        if !movies.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title2.weight(.semibold)).padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(movies, id: \.playbackKey) { movie in
                            VStack(alignment:.leading) {
                                if editable {
                                    NavigationLink {
                                        MediaDetail(movie: movie, selectedEpisode: movie)
                                    } label: {
                                        card(movie)
                                    }.accessibilityLabel("Details for " + movie.displayTitle)
                                } else {
                                    Button { model.play(movie) } label: { card(movie) }
                                        .accessibilityLabel("Play " + movie.displayTitle)
                                }
                            }.buttonStyle(.plain).frame(width: width, alignment: .leading)
                            .overlay(alignment:.topTrailing) {
                                if editable {
                                    Menu {
                                        Button("Remove from Continue Watching") { household.removeHistory(movie) }
                                        Button("Mark as watched") { household.markWatched(movie) }
                                    } label: { Image(systemName:"ellipsis").padding(6).background(.black.opacity(0.8),in:Circle()).frame(minWidth:44,minHeight:44) }
                                    .accessibilityLabel("Options for " + movie.displayTitle)
                                }
                            }
                        }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
            }
        }
    }

    private func card(_ movie: Movie) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Poster(movie: movie.heroArtwork, api: model.api, fills: true)
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottomLeading) {
                    if editable {
                        ProgressView(value: household.progress(movie))
                            .padding(10).background(.black.opacity(0.68))
                            .accessibilityLabel("Viewing progress")
                    } else {
                        Image(systemName: "play.fill").padding(10)
                            .background(.black.opacity(0.78), in: Circle()).padding(8)
                    }
                }.clipShape(.rect(cornerRadius: 14))
            Text(movie.title).font(.headline).lineLimit(2)
            if movie.mediaType != "movie" {
                Text("Season \(movie.season) · Episode \(movie.episode)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
#endif
