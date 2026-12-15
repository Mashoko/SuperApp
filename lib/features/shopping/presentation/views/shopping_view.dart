import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:mvvm_sip_demo/core/routes.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/checkout_bar.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/product_list_tile.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/product_grid_item.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/shopping_search_bar.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/category_pills.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/widgets/promotional_banner.dart';

class ShoppingView extends StatefulWidget {
  final VoidCallback? onBack;

  const ShoppingView({super.key, this.onBack});

  @override
  State<ShoppingView> createState() => _ShoppingViewState();
}

class _ShoppingViewState extends State<ShoppingView> {
  bool _isGridView = false;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    Future.microtask(() {
      context.read<ShoppingViewModel>().loadProducts();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      final viewModel = Provider.of<ShoppingViewModel>(context, listen: false);
      viewModel.loadMoreProducts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.colors.page,
      body: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            Column(
              children: [
                // Top Bar
                Consumer<ShoppingViewModel>(
                  builder: (context, viewModel, child) {
                    final itemCount = viewModel.cart['item_count'] as int? ?? 0;
                    return ShoppingSearchBar(
                      onBackPressed:
                          widget.onBack ?? () { Future.delayed(Duration.zero, () { if (context.mounted) Navigator.pop(context); }); },
                      onCartPressed: () =>
                          Navigator.pushNamed(context, Routes.cart),
                      cartItemCount: itemCount,
                      onSearch: (query) {
                        final vm = context.read<ShoppingViewModel>();
                        if (query.isEmpty) {
                          vm.clearSearch();
                        } else {
                          vm.addRecentSearch(query);
                          vm.searchProducts(query);
                        }
                      },
                    );
                  },
                ),

                Expanded(
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Promotional Banner
                        Consumer<ShoppingViewModel>(
                          builder: (context, viewModel, child) {
                            return PromotionalBanner(
                              banner: viewModel.banners.isNotEmpty
                                  ? viewModel.banners.first
                                  : null,
                            );
                          },
                        ),
                        const SizedBox(height: 16),

                        // Categories (Pills)
                        Consumer<ShoppingViewModel>(
                          builder: (context, viewModel, child) {
                            return CategoryPills(
                              categories: viewModel.categories,
                              selectedCategory: viewModel.selectedCategory,
                              onCategorySelected: (category) {
                                viewModel.selectCategory(category);
                              },
                            );
                          },
                        ),
                        const SizedBox(height: 16),

                        // Section Header + Toggle
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                "Popular Products",
                                style: Theme.of(context)
                                    .textTheme
                                    .titleLarge
                                    ?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: context.colors.text,
                                    ),
                              ),
                              IconButton(
                                icon: Icon(
                                  _isGridView
                                      ? Icons.view_list
                                      : Icons.grid_view,
                                  color: context.colors.text,
                                ),
                                onPressed: () {
                                  setState(() {
                                    _isGridView = !_isGridView;
                                  });
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Product List/Grid
                        Consumer<ShoppingViewModel>(
                          builder: (context, viewModel, child) {
                            if (viewModel.isLoading &&
                                viewModel.products.isEmpty) {
                              return const Padding(
                                padding: EdgeInsets.only(top: 64),
                                child: Center(
                                    child: CircularProgressIndicator()),
                              );
                            }

                            if (viewModel.errorMessage != null &&
                                viewModel.products.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.all(32),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.wifi_off,
                                        size: 64, color: context.colors.textMuted),
                                    const SizedBox(height: 16),
                                    Text(
                                      viewModel.errorMessage!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          color: context.colors.textMuted),
                                    ),
                                    const SizedBox(height: 16),
                                    ElevatedButton.icon(
                                      onPressed: () =>
                                          viewModel.loadProducts(),
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('Retry'),
                                    ),
                                  ],
                                ),
                              );
                            }

                            if (!viewModel.isLoading &&
                                viewModel.products.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.all(32),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.search_off,
                                        size: 64,
                                        color: context.colors.textMuted),
                                    const SizedBox(height: 16),
                                    Text(
                                      viewModel.searchQuery.isNotEmpty
                                          ? 'No results for "${viewModel.searchQuery}"'
                                          : 'No products found',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          color: context.colors.textSecondary,
                                          fontSize: 16),
                                    ),
                                  ],
                                ),
                              );
                            }

                            // Room at the end so the last product scrolls clear of the
                            // floating nav bar and the chat button above it (same as the home tab).
                            final bottomPadding = EdgeInsets.only(
                                bottom: 200 + MediaQuery.of(context).padding.bottom,
                                left: 16,
                                right: 16);

                            if (_isGridView) {
                              return GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                padding: bottomPadding,
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  childAspectRatio: 0.75,
                                  crossAxisSpacing: 16,
                                  mainAxisSpacing: 16,
                                ),
                                itemCount: viewModel.products.length,
                                itemBuilder: (context, index) {
                                  final product = viewModel.products[index];
                                  return ProductGridItem(
                                    product: product,
                                  );
                                },
                              );
                            } else {
                              return ListView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                padding:
                                    bottomPadding.copyWith(left: 0, right: 0),
                                itemCount: viewModel.products.length,
                                itemBuilder: (context, index) {
                                  final product = viewModel.products[index];
                                  return ProductListTile(
                                    product: product,
                                  );
                                },
                              );
                            }
                          },
                        ),

                        Consumer<ShoppingViewModel>(
                          builder: (context, viewModel, child) {
                            if (viewModel.isMoreLoading) {
                              return const Padding(
                                padding: EdgeInsets.all(16.0),
                                child:
                                    Center(child: CircularProgressIndicator()),
                              );
                            }
                            return const SizedBox(
                                height: 100); // Space for checkout bar
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),

            // Checkout Bar
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Consumer<ShoppingViewModel>(
                builder: (context, viewModel, child) {
                  final itemCount = viewModel.cart['item_count'] as int? ?? 0;
                  // JSON gives a whole-number total as an int.
                  final totalAmount =
                      (viewModel.cart['total'] as num?)?.toDouble() ?? 0.0;

                  return SafeArea(
                    child: CheckoutBar(
                      itemCount: itemCount,
                      totalAmount: totalAmount,
                      onCheckout: () {
                        Navigator.pushNamed(context, Routes.checkout);
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
